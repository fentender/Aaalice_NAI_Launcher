import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/constants/model_capabilities.dart';
import '../prompt/data/models/prompt/random_preset.dart';
import '../prompt/data/models/prompt/random_category.dart';
import '../prompt/data/models/prompt/random_tag_group.dart';
import '../prompt/data/models/prompt/tag_scope.dart';
import '../prompt/data/services/random_preset_generation_context.dart';
import '../prompt/data/services/random_prompt_generator.dart';
import '../prompt/data/services/official_random_prompt_generator.dart';
import '../prompt/data/services/official_wordlist_errata.dart';
import '../prompt/data/services/wordlist_service.dart';
import '../prompt/providers/random_preset_provider.dart';
import '../prompt/utils/prompt_edit_document.dart';
import 'studio_draft.dart';

typedef LibraryTarget = ({String? library, String? model});
final studioLibraryProvider = FutureProvider.autoDispose
    .family<StudioLibrary, LibraryTarget>((ref, target) async {
      final generator = ref.watch(randomPromptGeneratorProvider);
      final words = ref.watch(wordlistServiceProvider);
      var preset = StudioLibrary.template;
      if (target.library != null && target.library != preset.id) {
        ref.watch(
          randomPresetNotifierProvider.select(
            (state) => (
              state.presets.where((p) => p.id == target.library).firstOrNull,
              state.error,
            ),
          ),
        );
        final notifier = ref.read(randomPresetNotifierProvider.notifier);
        await notifier.whenLoaded;
        if (!ref.mounted) throw const LibraryUnavailable();
        final source = ref.read(randomPresetNotifierProvider);
        if (source.error != null) throw StateError(source.error!);
        preset =
            source.presets.where((p) => p.id == target.library).firstOrNull ??
            (throw const LibraryUnavailable());
      }
      if (preset.isDefault) {
        final profile = ModelCapabilityRegistry.tryOf(
          target.model ?? '',
        )?.randomPromptProfile;
        if (profile == null) throw const LibraryUnavailable();
        final type = WordlistType.values.firstWhere(
          (t) => t.generatorId == profile.name,
        );
        final data = correctedOfficialWordlist(
          await words.getOfficialWordlist(type),
        );
        return StudioLibrary(
          preset,
          [
            for (final group in data.groups)
              StudioGroup(group.id, group.semantic, [
                StudioSectionTerms(group.semantic, [
                  for (final e in group.entries)
                    if (e.value is String) e.text,
                ]),
              ]),
          ],
          official: OfficialRandomPromptGenerator(words),
          profile: profile,
        );
      }
      final groups = <StudioGroup>[];
      for (final category in preset.categories) {
        final sections = <StudioSectionTerms>[];
        for (final group in category.groups) {
          final terms = await generator.groupTerms(group);
          sections.add(
            StudioSectionTerms(group.name, terms.toList(), group: group),
          );
        }
        groups.add(
          StudioGroup(category.id, category.name, sections, category: category),
        );
      }
      return StudioLibrary(preset, groups, generator: generator);
    });

class LibraryUnavailable implements Exception {
  const LibraryUnavailable();
}

class StudioSectionTerms {
  const StudioSectionTerms(this.name, this.terms, {this.group});
  final String name;
  final List<String> terms;
  final RandomTagGroup? group;
}

class StudioGroup {
  const StudioGroup(this.key, this.name, this.sections, {this.category});
  final String key, name;
  final RandomCategory? category;
  final List<StudioSectionTerms> sections;
  bool get enabled => category?.enabled ?? true;
}

class StudioLibrary implements StudioGroups {
  StudioLibrary(
    this.preset,
    this.groups, {
    this.generator,
    this.official,
    this.profile,
  });
  // 可编辑模板和官网配方分别读取 catalog 和官方原始记录。
  static final template = RandomPreset.localTemplate;
  final RandomPreset preset;
  final List<StudioGroup> groups;
  final RandomPromptGenerator? generator;
  final OfficialRandomPromptGenerator? official;
  final RandomPromptProfile? profile;
  @override
  String get id => preset.id;
  int get other => groups.length;
  @override
  late final keys = {
    for (final (i, g) in groups.indexed) i: g.key,
    other: '__other__',
  };
  late final _index = _buildIndex();

  Map<String, int> _buildIndex() {
    final lookup = <String, int>{};
    for (final (i, g) in groups.indexed) {
      for (final s in g.sections) {
        for (final term in s.terms) {
          lookup.putIfAbsent(PromptAudit.normalize(term), () => i);
        }
      }
    }
    return lookup;
  }

  @override
  int locate(String normalized) => _index[normalized] ?? other;

  bool canDrawGroup(StudioDraft doc, int field, int group) {
    final source = groups.elementAtOrNull(group);
    return source != null &&
        source.enabled &&
        !doc.groupLocked(field, group) &&
        source.sections.any((section) => section.terms.isNotEmpty);
  }

  Future<List<String>> draw(
    StudioDraft doc,
    int field, {
    int? group,
    required Set<String> hidden,
  }) async {
    final selected = {
      for (var i = 0; i < groups.length; i++)
        if ((group == null || group == i) && canDrawGroup(doc, field, i))
          i,
    };
    if (selected.isEmpty) return [];
    final result = <String>[];
    if (official case final recipe?) {
      final output = await recipe.generate(profile: profile!);
      final role = field < 2
          ? null
          : output.characters.elementAtOrNull(field ~/ 2 - 1);
      final prompt = field < 2 ? output.mainPrompt : role?.prompt ?? '';
      result.addAll(PromptEditDocument.parse(prompt).map((s) => s.raw));
    } else {
      final context = RandomPresetGenerationContext(
        characterCount: doc.fields.length == 2 ? 1 : doc.fields.length ~/ 2 - 1,
      );
      for (final (i, g) in groups.indexed) {
        final existing = [
          for (final w in doc.words)
            if (w.field == field &&
                doc.group(w) == i &&
                (!selected.contains(i) || doc.locked(w)) &&
                !w.span.disabled)
              w.label,
        ];
        context.addCategoryTags(g.category!.key, existing, categoryId: g.key);
      }
      result.addAll(
        await generator!.drawForField(
          preset,
          categories: {for (final i in selected) groups[i].key},
          context: context,
          scope: doc.fields.length == 2
              ? TagScope.all
              : field < 2
              ? TagScope.global
              : TagScope.character,
        ),
      );
    }
    return result.where((raw) {
      final tags = PromptEditDocument.parse(raw);
      return tags.isNotEmpty &&
          tags.every(
            (s) =>
                s.complete &&
                s.leaves.every((leaf) {
                  final key = PromptAudit.normalize(leaf.label);
                  return !hidden.contains(key) &&
                      selected.contains(locate(key));
                }),
          );
    }).toList();
  }
}
