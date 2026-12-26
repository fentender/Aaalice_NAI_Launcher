import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_dock.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/library/data/models/gallery/gallery_index_admission.dart';
import 'package:nai_launcher/features/library/widgets/image_card/card_action_buttons.dart';
import 'package:nai_launcher/features/library/providers/local_gallery_provider.dart';
import 'package:nai_launcher/features/library/services/generation_history_storage_service.dart';
import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

class _Gallery extends LocalGalleryNotifier {
  final files = <String>[];
  final favorites = <String>{};
  @override
  LocalGalleryState build() => const LocalGalleryState(isInitialized: true);
  @override
  Future<GalleryIndexAdmission> addNewlySavedImages(List<String> paths) async {
    files.addAll(paths);
    return GalleryIndexAdmission.added;
  }

  @override
  Future<bool> isFavorite(String filePath) async =>
      favorites.contains(filePath);
  @override
  Future<bool> changeFavorite(String filePath, {bool? favorite}) async {
    if (favorites.remove(filePath)) return false;
    return favorites.add(filePath);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  setUpAll(() async {
    final parent = await Directory('tool/.tmp').create(recursive: true);
    directory = await parent.absolute.createTemp('gallery-test-');
    Hive.init(directory.path);
    await Hive.openBox<dynamic>(StorageKeys.settingsBox, bytes: Uint8List(0));
    await Hive.openLazyBox<dynamic>(StorageKeys.historyBox);
    await LocalStorageService().setImageSavePath(directory.path);
    await LocalStorageService().setSetting(
      StorageKeys.syncImagesToSystemGallery,
      true,
    );
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('独立作品收藏只入 App，重开后显式导出，取消收藏复用原图', (tester) async {
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    const channel = MethodChannel('com.aaalice.nai_launcher/media_store');
    final messenger = tester.binding.defaultBinaryMessenger;
    const temp = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(temp, (call) async => directory.path);
    final exported = <String>[];
    var deny = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (deny) throw PlatformException(code: 'media_permission_denied');
      exported.add(call.arguments['sourcePath'] as String);
      return 'content://media/images/1';
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(temp, null);
      PlatformCapabilities.debugOverride = null;
    });
    final gallery = _Gallery();
    final history = GenerationHistoryStorageService();
    final container = ProviderContainer(
      overrides: [
        localGalleryNotifierProvider.overrideWith(() => gallery),
        generationHistoryStorageServiceProvider.overrideWithValue(history),
      ],
    );
    addTearDown(container.dispose);
    final source = GeneratedImage(
      id: 'only-in-work',
      width: 2,
      height: 2,
      bytes: img.encodePng(img.Image(width: 2, height: 2)),
    );
    await tester.runAsync(() => history.creations.accept(source, 'work'));
    Future<void> press(String id) async {
      final button = tester.widget<ImageCardOverlayActionButton>(
        find.ancestor(
          of: find.byKey(ValueKey('creation-image-$id')),
          matching: find.byType(ImageCardOverlayActionButton),
        ),
      );
      await tester.runAsync(() async => await button.config.invoke());
      await tester.pumpAndSettle();
    }

    Future<void> show(GeneratedImage image) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: CanvasImageButtons(
                key: ObjectKey(image),
                image: image,
                overlay: true,
                onEdit: () {},
                onMore: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(source);
    await press('export');
    expect(exported, hasLength(1));
    expect(gallery.files, isEmpty);
    expect(gallery.favorites, isEmpty);
    exported.clear();
    await press('favorite');
    expect(exported, isEmpty);
    expect(gallery.favorites, {gallery.files.single});
    final reopened = (await tester.runAsync(
      () => history.creations.image(source.id),
    ))!;
    expect(reopened.filePath, gallery.files.single);
    await show(reopened);
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    deny = true;
    await press('export');
    expect(exported, isEmpty);
    expect(gallery.favorites, {gallery.files.single});
    deny = false;
    await press('export');
    expect(exported, gallery.files);
    expect(gallery.favorites, {gallery.files.single});
    await press('favorite');
    expect(gallery.favorites, isEmpty);
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    expect(gallery.files, hasLength(1));
    expect(File(gallery.files.single).existsSync(), isTrue);
    expect(exported, hasLength(1));
  });
}
