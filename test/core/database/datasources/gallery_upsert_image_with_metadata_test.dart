import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/features/artwork/creation_material.dart';
import 'package:nai_launcher/infrastructure/database/connection_pool_holder.dart';
import 'package:nai_launcher/features/library/data/services/gallery/gallery_filter_service.dart';
import 'package:nai_launcher/features/library/data/services/metadata/unified_metadata_parser.dart';
import 'package:nai_launcher/features/library/services/generation_history_storage_service.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_models.dart';
import 'package:nai_launcher/features/library/database/datasources/gallery_data_source.dart';
import 'package:nai_launcher/features/library/data/models/gallery/local_image_record.dart';
import 'package:nai_launcher/features/library/data/models/gallery/nai_image_metadata.dart';

import '../../../helpers/fixed_tag_usage_fixture.dart';
import '../../../helpers/gallery_database_sandbox.dart';

const _path = 'gallery/probe.png';
const _metadata = NaiImageMetadata(
  prompt: '1girl, lighthouse keeper',
  width: 832,
  height: 1216,
);

void main() {
  final sandbox = useGalleryDatabaseSandbox('gallery_upsert_with_metadata_');
  final scannedAt = DateTime(2026, 10, 24, 12);

  Future<int> write({
    NaiImageMetadata? metadata = _metadata,
    MetadataStatus statusWithoutMetadata = MetadataStatus.failed,
  }) {
    return sandbox.dataSource.upsertImageWithMetadata(
      filePath: _path,
      fileName: 'probe.png',
      fileSize: 1,
      createdAt: DateTime(2026),
      modifiedAt: DateTime(2026),
      metadata: metadata,
      statusWithoutMetadata: statusWithoutMetadata,
      lastScannedAt: scannedAt,
    );
  }

  Future<GalleryMetadataRecord?> storedMetadata(int imageId) async =>
      (await sandbox.dataSource.getMetadataByImageIds([imageId]))[imageId];

  test('内外同信息图片归生成图，普通图片独立，清空近期与重开图库后保持', () async {
    final bytes = await novelAiPngBytes('snow scarf');
    final plain = img.encodePng(img.Image(width: 2, height: 2));
    final files = <File>[];
    for (final name in ['generated', 'external', 'plain']) {
      final file = File(p.join(sandbox.root.path, '$name.png'));
      await file.writeAsBytes(name == 'plain' ? plain : bytes);
      files.add(file);
      final metadata = UnifiedMetadataParser.parseFromImage(
        await file.readAsBytes(),
      ).metadata;
      expect(metadata?.hasData == true, name != 'plain');
      await sandbox.dataSource.upsertImageWithMetadata(
        filePath: file.path,
        fileName: p.basename(file.path),
        fileSize: await file.length(),
        createdAt: scannedAt,
        modifiedAt: scannedAt,
        metadata: metadata,
        statusWithoutMetadata: MetadataStatus.failed,
        lastScannedAt: scannedAt,
      );
    }

    final album = await sandbox.dataSource.albums.createAlbum(name: '雪景');
    final first = await sandbox.dataSource.getImageIdByPath(files.first.path);
    await sandbox.dataSource.albums.addImagesToAlbum(album, [first!]);

    Future<void> verify() async {
      final filters = GalleryFilterService(sandbox.dataSource);
      Future<List<File>> matching(bool? generated) async {
        final result = await filters.applyFilters(
          files,
          FilterCriteria(hasGeneration: generated),
        );
        return result.files;
      }

      final members = await filters.applyFilters(
        files,
        FilterCriteria(albumId: album),
      );
      expect(members.files, [files.first]);
      expect(await matching(null), files);
      expect(await matching(true), files.take(2));
      expect(await matching(false), [files.last]);
      expect(await matching(true), files.take(2));
      expect(
        await sandbox.dataSource.advancedSearch(
          textQuery: 'scarf',
          hasGeneration: false,
        ),
        isEmpty,
      );
    }

    await Hive.openLazyBox<dynamic>(StorageKeys.historyBox);
    final history = GenerationHistoryStorageService();
    final image = GeneratedImage(
      id: 'generated',
      bytes: bytes,
      width: 2,
      height: 2,
    );
    await history.persistImages(changedImages: [image], order: [image.id]);
    expect(await history.load(), hasLength(1));
    await history.creations.accept(image, 'snow');
    await history.creations.addProjects([
      GeneratedImage(id: 'plain', bytes: plain, width: 2, height: 2),
    ]);
    await verify();
    await history.clear();
    expect(await history.load(), isEmpty);
    await verify();
    await sandbox.dataSource.dispose();
    await ConnectionPoolHolder.dispose();
    await ConnectionPoolHolder.initialize(
      dbPath: p.join(sandbox.root.path, 'gallery.db'),
      maxConnections: 2,
    );
    sandbox.dataSource = GalleryDataSource();
    await sandbox.dataSource.initialize();
    await verify();
    await Hive.lazyBox<dynamic>(StorageKeys.historyBox).close();
    await Hive.openLazyBox<dynamic>(StorageKeys.historyBox);
    final restored = GenerationHistoryStorageService();
    expect(await restored.load(), isEmpty);
    expect(restored.creations.find('generated')?.token, 'snow');
    expect(restored.creations.find('plain')?.current, 'plain');
    expect((await restored.creations.image('generated')).bytes, bytes);
    final reference = await MaterialCandidate.file(
      files.first.path,
      await files.first.length(),
      scannedAt,
    ).resolve();
    expect(reference.bytes, bytes);
    expect(reference.path, files.first.path);
  });

  test('marks the row success once its metadata is stored', () async {
    final imageId = await write();

    final image = await sandbox.dataSource.getImageById(imageId);
    expect(image?.metadataStatus, MetadataStatus.success);
    expect(image?.lastScannedAt, scannedAt);
    expect(image?.width, 832);
    expect(image?.height, 1216);
    expect(image?.aspectRatio, closeTo(832 / 1216, 1e-9));
    expect(image?.resolutionKey, '832x1216');
    expect((await storedMetadata(imageId))?.prompt, _metadata.prompt);
    expect(await sandbox.dataSource.advancedSearch(textQuery: 'lighthouse'), [
      imageId,
    ]);
  });

  test('a rejected metadata write leaves the row retryable', () async {
    await sandbox.rejectMetadataWrites();

    await expectLater(write(), throwsA(anything));

    final imageId = await sandbox.dataSource.getImageIdByPath(_path);
    expect(imageId, isNotNull);
    final image = await sandbox.dataSource.getImageById(imageId!);
    expect(image?.metadataStatus, MetadataStatus.transientFailure);
    expect(image?.lastScannedAt, scannedAt);
    expect(await storedMetadata(imageId), isNull);
  });

  test('rewriting after a rejected write completes the same row', () async {
    await sandbox.rejectMetadataWrites();
    await expectLater(write(), throwsA(anything));
    final failedId = await sandbox.dataSource.getImageIdByPath(_path);
    await sandbox.allowMetadataWrites();

    final imageId = await write();

    expect(imageId, failedId);
    final image = await sandbox.dataSource.getImageById(imageId);
    expect(image?.metadataStatus, MetadataStatus.success);
    expect((await storedMetadata(imageId))?.prompt, _metadata.prompt);
  });

  test('records the caller status when there is no metadata', () async {
    for (final metadata in const [null, NaiImageMetadata(width: 64)]) {
      final imageId = await write(
        metadata: metadata,
        statusWithoutMetadata: MetadataStatus.transientFailure,
      );

      final image = await sandbox.dataSource.getImageById(imageId);
      expect(image?.metadataStatus, MetadataStatus.transientFailure);
      expect(image?.width, metadata?.width);
      expect(await storedMetadata(imageId), isNull);
    }
  });

  test('refuses to claim success without metadata', () async {
    await expectLater(
      write(metadata: null, statusWithoutMetadata: MetadataStatus.success),
      throwsArgumentError,
    );

    expect(await sandbox.dataSource.getImageIdByPath(_path), isNull);
  });
}
