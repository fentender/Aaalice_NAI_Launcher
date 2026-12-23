import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/gallery/cache/local_gallery_thumbnail_provider.dart';

import 'helpers/app_bootstrap_effects_harness.dart';

void main() {
  Future<void> pumpEffects(WidgetTester tester) async {
    await pumpAppBootstrapEffects(tester);
    // 组件树卸载后观察者收不到生命周期，静态调度器要直接还原
    addTearDown(
      () => LocalGalleryThumbnailProvider.setAppLifecycleState(
        AppLifecycleState.resumed,
      ),
    );
  }

  void enter(WidgetTester tester, List<AppLifecycleState> states) {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  testWidgets('a visible window that lost focus keeps decoding images', (
    tester,
  ) async {
    await pumpEffects(tester);

    enter(tester, const [AppLifecycleState.inactive]);
    await tester.pump();

    expect(LocalGalleryThumbnailProvider.decodesAppVisible, isTrue);
  });

  testWidgets('a hidden window pauses decoding until it is visible again', (
    tester,
  ) async {
    await pumpEffects(tester);

    enter(tester, const [AppLifecycleState.inactive, AppLifecycleState.hidden]);
    await tester.pump();
    expect(LocalGalleryThumbnailProvider.decodesAppVisible, isFalse);

    enter(tester, const [AppLifecycleState.inactive]);
    await tester.pump();
    expect(LocalGalleryThumbnailProvider.decodesAppVisible, isTrue);
  });

  testWidgets('a paused app pauses decoding', (tester) async {
    await pumpEffects(tester);

    enter(tester, const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    await tester.pump();

    expect(LocalGalleryThumbnailProvider.decodesAppVisible, isFalse);
  });

  test('a later test starts with decoding resumed', () {
    expect(LocalGalleryThumbnailProvider.decodesAppVisible, isTrue);
  });
}
