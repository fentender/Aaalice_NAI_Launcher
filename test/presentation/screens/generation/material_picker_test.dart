import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/artwork/creation_material.dart';
import 'package:nai_launcher/features/artwork/screens/generation/material_picker.dart';
import 'package:nai_launcher/features/gallery/data/models/gallery/local_image_record.dart';
import 'package:nai_launcher/features/gallery/data/services/gallery/gallery_filter_service.dart';
import 'package:nai_launcher/features/gallery/data/services/gallery/local_gallery_service.dart';
import 'package:nai_launcher/features/gallery/providers/gallery_album_provider.dart';
import 'package:nai_launcher/features/gallery/providers/local_gallery_provider.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../../helpers/fake_save_file_picker.dart';

void main() {
  testWidgets('最近、收藏和素材库共享选择，确认按选取顺序去重，取消不回填', (tester) async {
    final history = _Images();
    final gallery = _Gallery();
    final photos = _Photos();
    useFakeFilePicker(photos);
    final selected = <CreationMaterial>[];
    var confirmations = 0;
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          imageGenerationNotifierProvider.overrideWith(() => history),
          localGalleryNotifierProvider.overrideWith(() => _Library(gallery)),
          galleryAlbumNotifierProvider.overrideWithBuild(
            (_, _) => const GalleryAlbumState(),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  final result = await pickCreationMaterials(
                    context,
                    limit: 3,
                    initial: selected,
                  );
                  if (result != null) {
                    confirmations++;
                    selected
                      ..clear()
                      ..addAll(result);
                  }
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> tab(String label) => tap(find.text(label));
    Future<void> select(int index) =>
        tap(find.byKey(ValueKey('material-recent-$index')));
    final warning = find.text('最多添加 3 张参考图片');
    Future<void> exceedLimit() async {
      photos.files = [
        history.images[0].bytes,
        history.images[2].bytes,
        history.images[3].bytes,
      ];
      await tab('相册');
      expect(warning, findsOneWidget);
      expect(find.text('确定 (2)'), findsOneWidget);
      expect(find.byKey(const ValueKey('material-photos-0')), findsNothing);
    }

    void expectOrder(int first, int second) {
      for (final (index, number) in [(first, '1'), (second, '2')]) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('material-recent-$index')),
            matching: find.text(number),
          ),
          findsOneWidget,
        );
      }
    }

    await tab('open');
    await select(1);
    await select(0);
    await tab('收藏');
    expect(gallery.criteria.showFavoritesOnly, isTrue);
    expect(find.text('2'), findsOneWidget);
    await tab('素材库');
    expect(gallery.criteria.showFavoritesOnly, isFalse);
    expect(find.text('2'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'lake');
    await tester.pump(const Duration(milliseconds: 300));
    expect(gallery.criteria.searchQuery, 'lake');
    await tab('相册');
    expect(find.text('确定 (2)'), findsOneWidget);
    await exceedLimit();
    photos.files = [history.images[0].bytes, history.images[2].bytes];
    await tab('相册');
    expect(find.text('确定 (3)'), findsOneWidget);
    await tab('最近');
    expectOrder(1, 0);
    await select(1);
    expect(find.text('确定 (2)'), findsOneWidget);
    await select(1);
    expect(warning, findsOneWidget);
    await tap(find.widgetWithIcon(IconButton, Icons.close));
    expect(warning, findsNothing);
    expect(confirmations, 0);
    expect(find.text('确定 (3)').hitTestable(), findsOneWidget);
    await tab('确定 (3)');
    expect(confirmations, 1);
    expect(selected.map((e) => e.bytes), [
      for (final i in [0, 2, 1]) history.images[i].bytes,
    ]);
    await tab('open');
    await select(0);
    await tab('取消');
    expect(confirmations, 1);
    expect(selected, hasLength(3));
    await tab('open');
    await select(2);
    await exceedLimit();
    expectOrder(0, 1);
    photos.files = [history.images[0].bytes, history.images[2].bytes];
    await tab('相册');
    await tab('最近');
    expectOrder(0, 1);
    expect(find.text('确定 (3)'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(warning, findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(warning, findsNothing);
    expectOrder(0, 1);
    expect(confirmations, 1);
    expect(find.text('确定 (3)').hitTestable(), findsOneWidget);
    await tab('确定 (3)');
    expect(confirmations, 2);
    expect(selected.map((e) => e.bytes), [
      for (final i in [0, 1, 2]) history.images[i].bytes,
    ]);
    await tab('open');
    for (final width in [320, 600, 840, 1180, 1600]) {
      await tester.binding.setSurfaceSize(Size(width.toDouble(), 640));
      await tester.pumpAndSettle();
      expect(find.text('确定 (3)').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(320, 560));
    await tester.pumpAndSettle();
    await tester.drag(find.text('收藏'), const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(find.text('素材库').hitTestable(), findsOneWidget);
    await tab('素材库');
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    expect(find.text('确定 (3)').hitTestable(), findsOneWidget);
    await tab('取消');
    expect(confirmations, 2);
    expect(tester.takeException(), isNull);
  });
}

class _Images extends ImageGenerationNotifier {
  final images = [
    for (var i = 0; i < 4; i++)
      GeneratedImage(
        id: 'image-$i',
        filePath: 'image-$i.png',
        width: i + 1,
        height: 2,
        bytes: img.encodePng(img.Image(width: i + 1, height: 2)),
        createdAt: DateTime(2026, 2, 10 - i),
      ),
  ];

  @override
  ImageGenerationState build() => ImageGenerationState(history: images);
}

class _Library extends LocalGalleryNotifier {
  _Library(this.gallery);
  final _Gallery gallery;
  @override
  Future<LocalGalleryService> getService() async => gallery;
}

class _Gallery implements LocalGalleryService {
  FilterCriteria criteria = const FilterCriteria();
  @override
  Future<LocalGalleryQueryPage> queryPage({
    required int page,
    int pageSize = 50,
    FilterCriteria criteria = const FilterCriteria(),
    bool includeFilePathMatches = false,
  }) async {
    this.criteria = criteria;
    return LocalGalleryQueryPage(
      records: [
        LocalImageRecord(
          path: 'image-0.png',
          size: 42,
          isFavorite: true,
          modifiedAt: DateTime(2025),
        ),
      ],
      page: 0,
      pageSize: pageSize,
      totalCount: 1,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Photos extends FilePicker {
  List<Uint8List>? files;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    expect(allowMultiple, isTrue);
    return files == null
        ? null
        : FilePickerResult([
            for (final data in files!)
              PlatformFile(name: 'photo.png', size: data.length, bytes: data),
          ]);
  }
}
