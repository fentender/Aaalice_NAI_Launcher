
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/generation_controls/batch_settings_button.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/generation_controls/generation_controls.dart';
import 'package:nai_launcher/features/prompt/screens/generation/widgets/generation_controls/random_mode_toggle.dart';
import 'package:nai_launcher/shared/widgets/common/draggable_number_input.dart';
import 'package:nai_launcher/shared/widgets/common/surface_ink_well.dart';
import 'package:nai_launcher/features/generation/widgets/generation/auto_save_toggle_chip.dart';

import '../../../../../helpers/ink_expectations.dart';

void main() {
  testWidgets('画布底栏仅保留生成操作与费用，数量在一级控件编辑', (tester) async {
    final storage = _MemoryLocalStorageService({
      StorageKeys.autoSaveImages: false,
      StorageKeys.showRandomPromptTools: true,
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: _footerOverrides(storage: storage),
        child: const MaterialApp(
          locale: Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 180,
              child: GenerationControls(compact: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(AutoSaveToggleChip), findsNothing);
    expect(find.byType(DraggableNumberInput), findsNothing);
    expect(find.byType(BatchSettingsButton), findsNothing);
    expect(find.byIcon(Icons.playlist_add), findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.text('生成 1 张')));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byIcon(Icons.playlist_add), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'compact footer uses one row when it fits and wraps only when necessary',
    (tester) async {
      final storage = _MemoryLocalStorageService({
        StorageKeys.autoSaveImages: false,
        StorageKeys.showRandomPromptTools: true,
      });

      for (final scenario in const [
        (width: 320.0, textScale: 1.0, singleLine: true),
        (width: 400.0, textScale: 1.0, singleLine: true),
        (width: 438.0, textScale: 1.0, singleLine: true),
        (width: 475.0, textScale: 1.0, singleLine: true),
        (width: 497.0, textScale: 1.0, singleLine: true),
        (width: 590.0, textScale: 1.0, singleLine: true),
        (width: 700.0, textScale: 1.0, singleLine: true),
        (width: 840.0, textScale: 1.0, singleLine: true),
        (width: 320.0, textScale: 3.0, singleLine: false),
        // 三倍字号下「生成 1 张」与随机开关在窄栏需要两行，宽栏保持单行。
        (width: 475.0, textScale: 3.0, singleLine: true),
        (width: 590.0, textScale: 3.0, singleLine: true),
        (width: 700.0, textScale: 3.0, singleLine: true),
        (width: 840.0, textScale: 3.0, singleLine: true),
      ]) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: _footerOverrides(storage: storage),
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scenario.textScale)),
                child: child!,
              ),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    key: const ValueKey('footer-test-bounds'),
                    width: scenario.width,
                    height: 600,
                    child: const GenerationControls(compact: true),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final footerRect = tester.getRect(
          find.byKey(const ValueKey('footer-test-bounds')),
        );
        final primaryRect = tester.getRect(
          find.byKey(const ValueKey('generation-footer-primary-action')),
        );
        final actionFinders = <Finder>[
          find.byType(RandomModeToggle),
        ];
        final actionRects = actionFinders.map(tester.getRect).toList();
        final reason =
            'width=${scenario.width}, textScale=${scenario.textScale}';

        expect(find.byType(FittedBox), findsNothing);
        expect(find.byType(SingleChildScrollView), findsNothing);
        expect(find.text('生成 1 张'), findsOneWidget);
        expect(find.text('7,384'), findsNothing);
        expect(find.text('自动保存'), findsNothing);
        expect(primaryRect.height, greaterThanOrEqualTo(48));
        for (final rect in [primaryRect, ...actionRects]) {
          expect(
            footerRect.inflate(0.01).contains(rect.topLeft) &&
                footerRect.inflate(0.01).contains(rect.bottomRight),
            isTrue,
            reason: '$reason clipped $rect',
          );
        }

        if (scenario.singleLine) {
          for (final rect in actionRects) {
            expect(
              rect.center.dy,
              closeTo(primaryRect.center.dy, 0.01),
              reason: '$reason unexpectedly wrapped',
            );
          }
          final randomRect = tester.getRect(find.byType(RandomModeToggle));
          expect(primaryRect.right, lessThan(randomRect.left), reason: reason);
          expect(
            randomRect.right,
            closeTo(footerRect.right, 0.01),
            reason: reason,
          );
          // 主按钮不再有固定下限，下限即自身内容宽度：标签必须完整落在按钮内。
          final labelRect = tester.getRect(find.text('生成 1 张'));
          expect(
            primaryRect.inflate(0.01).contains(labelRect.topLeft) &&
                primaryRect.inflate(0.01).contains(labelRect.bottomRight),
            isTrue,
            reason: '$reason 主按钮被压到放不下标签',
          );
        } else {
          expect(
            primaryRect.left,
            closeTo(footerRect.left, 0.01),
            reason: reason,
          );
          expect(
            primaryRect.right,
            closeTo(footerRect.right, 0.01),
            reason: reason,
          );
          for (final rect in actionRects) {
            expect(
              primaryRect.top,
              greaterThanOrEqualTo(rect.bottom + 7.9),
              reason: '$reason 主按钮换行后没有排在操作图标下方',
            );
          }
          if (scenario.textScale == 1 && scenario.width >= 438) {
            for (final rect in actionRects.skip(1)) {
              expect(
                rect.center.dy,
                closeTo(actionRects.first.center.dy, 0.01),
                reason: '$reason split footer actions across multiple rows',
              );
            }
          }
        }
        expect(tester.takeException(), isNull, reason: reason);
      }
    },
  );

  testWidgets('compact footer keeps its rows stable while generating', (
    tester,
  ) async {
    final storage = _MemoryLocalStorageService({
      StorageKeys.autoSaveImages: false,
      StorageKeys.showRandomPromptTools: true,
    });
    late ProviderContainer container;

    await tester.pumpWidget(
      ProviderScope(
        overrides: _footerOverrides(
          storage: storage,
          imageGeneration: _TestImageGenerationNotifier.new,
        ),
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return const MaterialApp(
              locale: Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 475,
                    height: 180,
                    child: GenerationControls(compact: true),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    final layoutFinder = find.byKey(
      const ValueKey('generation-footer-adaptive-layout'),
    );
    final primaryFinder = find.byKey(
      const ValueKey('generation-footer-primary-action'),
    );
    final idleLayoutSize = tester.getSize(layoutFinder);
    final idlePrimaryRect = tester.getRect(primaryFinder);

    final generationNotifier =
        container.read(imageGenerationNotifierProvider.notifier)
            as _TestImageGenerationNotifier;
    generationNotifier.setGenerating(true);
    await tester.pumpAndSettle();

    expect(find.text('取消'), findsOneWidget);
    expect(tester.getSize(layoutFinder), idleLayoutSize);
    expect(tester.getRect(primaryFinder), idlePrimaryRect);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'large-text batch controls keep cancel and skip reachable at each width',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final width in [320.0, 475.0, 600.0, 840.0, 1180.0, 1600.0]) {
        final notifier = await _pumpLargeTextBatchControls(tester, width);
        notifier.setBatchGenerating();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'width=$width');
        final primary = tester.getRect(
          find.byKey(const ValueKey('generation-footer-primary-action')),
        );
        final bounds = tester.getRect(
          find.byKey(const ValueKey('generation-footer-adaptive-layout')),
        );
        expect(bounds.inflate(0.01).contains(primary.topLeft), isTrue);
        expect(bounds.inflate(0.01).contains(primary.bottomRight), isTrue);
        final skip = find.text('跳过当前批次 1/2');
        expect(skip.hitTestable(), findsOneWidget);
        expect(find.text('取消').hitTestable(), findsOneWidget);
        await tester.tap(skip);
        expect(notifier.skipCount, 1);
        await tester.tap(find.text('取消'));
        expect(notifier.cancelCount, 1);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'width=$width');
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );
  testWidgets('preparing footer offers a cancel entry instead of a dead tap', (
    tester,
  ) async {
    final storage = _MemoryLocalStorageService({
      StorageKeys.autoSaveImages: false,
      StorageKeys.showRandomPromptTools: true,
    });
    late ProviderContainer container;

    await tester.pumpWidget(
      ProviderScope(
        overrides: _footerOverrides(
          storage: storage,
          imageGeneration: _TestImageGenerationNotifier.new,
        ),
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return const MaterialApp(
              locale: Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 475,
                    height: 180,
                    child: GenerationControls(compact: true),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    expect(find.text('生成 1 张'), findsOneWidget);

    final notifier =
        container.read(imageGenerationNotifierProvider.notifier)
            as _TestImageGenerationNotifier;
    notifier.setPreparing();
    // 转圈是无限动画，只能定量 pump，不能 pumpAndSettle。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('取消'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.stop_circle_outlined), findsNothing);

    await tester.tap(find.text('取消'));
    await tester.pump();

    expect(notifier.cancelCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('batch settings desktop form follows its content height', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith(
            (ref) => _MemoryLocalStorageService({}),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Center(child: BatchSettingsButton(showLabel: true)),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byType(BatchSettingsButton));
    await tester.pumpAndSettle();

    final surface = find.byKey(const ValueKey('adaptive-centered-form'));
    expect(surface, findsOneWidget);
    expect(tester.getSize(surface).height, lessThan(480));
    expect(tester.getRect(surface).center.dy, moreOrLessEquals(400));
    expect(tester.widget<ListView>(find.byType(ListView)).shrinkWrap, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('batch settings uses a scrollable compact form at worst width', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    late ProviderContainer container;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith(
            (ref) => _MemoryLocalStorageService({}),
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(3)),
                child: child!,
              ),
              home: const Scaffold(
                body: Center(child: BatchSettingsButton(showLabel: true)),
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byType(BatchSettingsButton));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('adaptive-bottom-sheet')), findsOneWidget);
    expect(find.byType(ListView), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('4'));
    await tester.pump();
    expect(container.read(imagesPerRequestProvider), 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets('批次选项的悬停与按压反馈画在选项底色之上', (tester) async {
    await _pumpBatchSettingsForm(tester);
    final option = _batchOption('3');
    final theme = Theme.of(tester.element(option));
    final resting = theme.colorScheme.surfaceContainerHighest;

    await hoverOver(tester, option);
    expectInkOnTop(tester, option, ink: theme.hoverColor, below: resting);

    final press = await pressAndHold(tester, option);
    expectInkOnTop(tester, option, ink: theme.highlightColor, below: resting);
    await press.up();
    await tester.pumpAndSettle();
  });

  testWidgets(
    '键盘聚焦到已选批次时焦点高亮不被主色底盖住',
    (tester) async {
      await _pumpBatchSettingsForm(tester);
      final option = _batchOption('1');
      final theme = Theme.of(tester.element(option));

      await tabUntilFocused(
        tester,
        find.descendant(of: option, matching: find.byType(InkWell)),
      );
      expectInkOnTop(
        tester,
        option,
        ink: theme.focusColor,
        below: theme.colorScheme.primary,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('官网式左栏宽度换行时生成按钮仍排在操作图标下方', (tester) async {
    final storage = _MemoryLocalStorageService({
      StorageKeys.autoSaveImages: false,
      StorageKeys.showRandomPromptTools: true,
    });

    for (final scenario in const [
      (width: 200.0, textScale: 1.0, wrapped: false),
      (width: 320.0, textScale: 3.0, wrapped: true),
      (width: 360.0, textScale: 3.0, wrapped: false),
    ]) {
      await tester.pumpWidget(
        ProviderScope(
          overrides: _footerOverrides(
            storage: storage,
          ),
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scenario.textScale)),
              child: child!,
            ),
            home: Scaffold(
              body: SizedBox(
                width: scenario.width,
                height: 400,
                child: const GenerationControls(compact: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final reason =
          'width=${scenario.width}, textScale=${scenario.textScale}';
      final primaryRect = tester.getRect(
        find.byKey(const ValueKey('generation-footer-primary-action')),
      );
      final actionRects = <Finder>[
        find.byType(RandomModeToggle),
      ].map(tester.getRect).toList();

      for (final rect in actionRects) {
        if (scenario.wrapped) {
          expect(
            primaryRect.top,
            greaterThanOrEqualTo(rect.bottom),
            reason: '$reason 生成按钮排到了操作图标上方',
          );
        } else {
          expect(
            primaryRect.center.dy,
            closeTo(rect.center.dy, 0.01),
            reason: '$reason 能放下时应保持单行',
          );
        }
      }
      expect(find.text('生成 1 张'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}


Future<void> _pumpBatchSettingsForm(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1000, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localStorageServiceProvider.overrideWith(
          (ref) => _MemoryLocalStorageService({}),
        ),
      ],
      child: const MaterialApp(
        locale: Locale('zh'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: Center(child: BatchSettingsButton())),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.byType(BatchSettingsButton));
  await tester.pumpAndSettle();
}

Finder _batchOption(String value) =>
    find.ancestor(of: find.text(value), matching: find.byType(SurfaceInkWell));

Future<_TestImageGenerationNotifier> _pumpLargeTextBatchControls(
  WidgetTester tester,
  double width,
) async {
  await tester.binding.setSurfaceSize(Size(width, 900));
  final storage = _MemoryLocalStorageService({
    StorageKeys.autoSaveImages: false,
    StorageKeys.showRandomPromptTools: true,
  });
  final container = ProviderContainer(
    overrides: _footerOverrides(
      storage: storage,
      imageGeneration: _TestImageGenerationNotifier.new,
    ),
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(3)),
          child: child!,
        ),
        locale: const Locale('zh'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: 800,
              child: const GenerationControls(compact: true),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container.read(imageGenerationNotifierProvider.notifier)
      as _TestImageGenerationNotifier;
}






class _TestImageGenerationNotifier extends ImageGenerationNotifier {
  int cancelCount = 0;
  int skipCount = 0;

  void setBatchGenerating() {
    state = const ImageGenerationState(
      status: GenerationStatus.generating,
      currentImage: 1,
      totalImages: 2,
    );
  }

  @override
  void skipCurrentRequest() {
    skipCount++;
  }

  @override
  ImageGenerationState build() => const ImageGenerationState();

  void setGenerating(bool value) {
    state = ImageGenerationState(
      status: value ? GenerationStatus.generating : GenerationStatus.idle,
    );
  }

  void setPreparing() {
    state = const ImageGenerationState(isSubmitting: true);
  }

  @override
  void cancel() {
    cancelCount += 1;
    state = const ImageGenerationState();
  }
}

class _MemoryLocalStorageService extends LocalStorageService {
  _MemoryLocalStorageService(this.values);

  final Map<String, Object?> values;

  @override
  T? getSetting<T>(String key, {T? defaultValue}) {
    return values.containsKey(key) ? values[key] as T? : defaultValue;
  }

  @override
  Future<void> setSetting<T>(String key, T value) async {
    values[key] = value;
  }
}

class _TestKritaBridgeNotifier extends KritaBridgeNotifier {
  @override
  Future<void> close() async {}
}

class _TestReplicationQueueNotifier extends ReplicationQueueNotifier {
  @override
  ReplicationQueueState build() => const ReplicationQueueState();
}

class _TestQueueExecutionNotifier extends QueueExecutionNotifier {
  @override
  QueueExecutionState build() => const QueueExecutionState();
}



/// tier 3 且带配额，才会让 Opus 徽章真正占位（默认模型 V5 有配额上限）。



List<Override> _footerOverrides({
  required LocalStorageService storage,
  ImageGenerationNotifier Function()? imageGeneration,
}) => [
  if (imageGeneration != null)
    imageGenerationNotifierProvider.overrideWith(imageGeneration),
  localStorageServiceProvider.overrideWith((ref) => storage),
  kritaBridgeNotifierProvider.overrideWith(_TestKritaBridgeNotifier.new),
  replicationQueueNotifierProvider.overrideWith(
    _TestReplicationQueueNotifier.new,
  ),
  queueExecutionNotifierProvider.overrideWith(_TestQueueExecutionNotifier.new),
];
