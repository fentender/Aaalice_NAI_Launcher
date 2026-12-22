import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../../data/models/prompt/random_tag_group.dart';
import '../../../data/models/prompt/tag_category.dart';
import '../../../data/models/prompt/tag_library.dart';
import '../../../data/models/prompt/weighted_tag.dart';
import '../../../providers/tag_library_provider.dart';
import '../../../../../shared/themes/core/layered_surface_style.dart';
import '../../../../../shared/widgets/common/translated_tag_text.dart';
import '../../../../../shared/widgets/common/themed_input_dialog.dart';

/// 词组编辑面板的标签页；内置词库的标签可达数千条，按需构建
class TagGroupTagsSliver extends ConsumerWidget {
  const TagGroupTagsSliver({
    super.key,
    required this.group,
    required this.tagCount,
    this.onWeightChanged,
  });

  final RandomTagGroup group;
  final int tagCount;
  final void Function(int index, int weight)? onWeightChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final tags = tagGroupTags(
      group,
      () => ref.watch(tagLibraryNotifierProvider).library,
    );

    return SliverPadding(
      padding: const EdgeInsets.all(16),
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                l10n.randomManager_tagsTab(tagCount),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          DecoratedSliver(
            decoration: BoxDecoration(
              color: controlSurfaceColor(colorScheme),
              borderRadius: BorderRadius.circular(8),
              boxShadow: [
                BoxShadow(
                  color: colorScheme.shadow.withValues(alpha: 0.05),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
            sliver: SliverPadding(
              padding: const EdgeInsets.all(12),
              sliver: tags.isEmpty
                  ? SliverToBoxAdapter(
                      child: Center(
                        child: Text(
                          l10n.randomManager_noTags,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  : SliverList.builder(
                      itemCount: tags.length,
                      itemBuilder: (context, index) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: TranslatedTagText(
                                tags[index].tag,
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            if (onWeightChanged != null)
                              Flexible(
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: TextButton(
                                    key: ValueKey(
                                      'dictionary-tag-weight-$index',
                                    ),
                                    onPressed: () async {
                                      final value =
                                          await ThemedInputDialog.show(
                                            context: context,
                                            title: l10n.tagMode_weight,
                                            initialValue:
                                                '${tags[index].weight}',
                                            validator: (value) =>
                                                (int.tryParse(value.trim()) ??
                                                        -1) <
                                                    0
                                                ? l10n.editor_nonNegativeNumber
                                                : null,
                                          );
                                      if (context.mounted && value != null) {
                                        onWeightChanged!(
                                          index,
                                          int.parse(value.trim()),
                                        );
                                      }
                                    },
                                    child: Text(
                                      '${l10n.tagMode_weight} ${tags[index].weight}',
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 词组的全部标签；内置词库来源的标签不存放在词组里，按来源分类从词库读取
///
/// 只有内置词库来源才调用 [readLibrary]，其他来源不会因此加载词库。
List<WeightedTag> tagGroupTags(
  RandomTagGroup group,
  TagLibrary? Function() readLibrary,
) {
  if (group.sourceType != TagGroupSourceType.builtin) return group.tags;
  final category = TagSubCategory.values.firstWhereOrNull(
    (category) => category.name == group.sourceId,
  );
  final library = readLibrary();
  if (library == null || category == null) return const [];
  return library.getCategory(category);
}
