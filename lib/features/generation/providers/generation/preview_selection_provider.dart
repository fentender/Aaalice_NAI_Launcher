import 'package:flutter/widgets.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../settings/providers/history_click_behavior_provider.dart';
import '../image_generation_provider.dart';

part 'preview_selection_provider.g.dart';

@Riverpod(keepAlive: true)
class GenerationPreviewSelection extends _$GenerationPreviewSelection {
  Object _revision = Object();
  Object get revision => _revision;

  @override
  String? build() {
    ref.listen(imageGenerationNotifierProvider, (previous, next) {
      final selectedId = state;
      if (selectedId == null) return;
      if (previous?.panelImages != next.panelImages &&
          next.findImageById(selectedId) == null) {
        clear();
        return;
      }
      if (next.displayImages.isEmpty) return;
      final previousDisplayIds = previous?.displayImages
          .map((image) => image.id)
          .toList(growable: false);
      final nextDisplayIds = next.displayImages
          .map((image) => image.id)
          .toList(growable: false);
      if (!_sameIds(previousDisplayIds, nextDisplayIds) &&
          !nextDisplayIds.contains(selectedId)) {
        clear();
      }
    });
    ref.listen(historyClickBehaviorNotifierProvider, (previous, next) {
      if (next == HistoryClickBehavior.openDetail) clear();
    });
    return null;
  }

  void select(String imageId) => _select(imageId);

  void clear() => _select(null);

  void _select(String? imageId) {
    if (state == imageId) return;
    _revision = Object();
    state = imageId;
    ref.read(imageGenerationNotifierProvider.notifier).protectPreview(imageId);
  }

  void selectNext() => _move(1);

  void selectPrevious() => _move(-1);

  void _move(int delta) {
    final images = ref.read(imageGenerationNotifierProvider).mergedPanelImages;
    if (images.isEmpty) return;
    if (state == null) {
      select(images.first.id);
      return;
    }

    final currentIndex = images.indexWhere((image) => image.id == state);
    if (currentIndex < 0) {
      select(images.first.id);
      return;
    }
    final targetIndex = (currentIndex + delta).clamp(0, images.length - 1);
    select(images[targetIndex].id);
  }
}

bool _sameIds(List<String>? previous, List<String> next) {
  if (previous == null || previous.length != next.length) return false;
  for (var index = 0; index < next.length; index++) {
    if (previous[index] != next[index]) return false;
  }
  return true;
}

@Riverpod(keepAlive: true)
FocusNode generationPreviewFocusNode(Ref ref) {
  final node = FocusNode(debugLabel: 'generation-preview');
  ref.onDispose(node.dispose);
  return node;
}
