import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../../shared/selection/card_selection.dart';
export '../../../shared/selection/card_selection.dart' show SelectionModeState;

part 'vibe_library_selection_provider.g.dart';

@riverpod
class VibeLibrarySelectionNotifier extends _$VibeLibrarySelectionNotifier
    with CardSelectionCommands {
  @override
  SelectionModeState build() => const SelectionModeState();
}
