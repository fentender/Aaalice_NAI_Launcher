import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Mobile workspaces that temporarily own the full screen and hide shell chrome.
enum MobileShellOverlay { promptEditor, canvasConversation }

class MobileShellOverlayNotifier extends Notifier<Set<MobileShellOverlay>> {
  @override
  Set<MobileShellOverlay> build() => const {};

  void setActive(MobileShellOverlay overlay, bool active) {
    if (active == state.contains(overlay)) return;
    state = active ? {...state, overlay} : ({...state}..remove(overlay));
  }

  void clearGenerationOverlays() {
    // 整个 ProviderScope 先于移动布局销毁时，已没有壳层需要恢复。
    if (!ref.mounted || state.isEmpty) return;
    state = const {};
  }
}

final mobileShellOverlayNotifierProvider =
    NotifierProvider<MobileShellOverlayNotifier, Set<MobileShellOverlay>>(
      MobileShellOverlayNotifier.new,
    );
