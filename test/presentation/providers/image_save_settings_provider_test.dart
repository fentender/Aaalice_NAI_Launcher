import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/save_naming/image_save_naming.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/features/settings/providers/image_save_settings_provider.dart';

void main() {
  late Directory directory;
  late LocalStorageService storage;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('image-save-settings-');
    Hive.init(directory.path);
    await Hive.openBox<dynamic>(StorageKeys.settingsBox, bytes: Uint8List(0));
    storage = LocalStorageService();
  });

  setUp(() async {
    await Hive.box<dynamic>(StorageKeys.settingsBox).clear();
  });

  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  ProviderContainer createContainer() {
    final container = ProviderContainer(
      overrides: [localStorageServiceProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('自动保存到 App 默认关闭，不读取旧相册同步开关，也不自动导出', () async {
    await storage.setSetting(StorageKeys.syncImagesToSystemGallery, true);
    final container = createContainer();
    expect(container.read(imageSaveSettingsNotifierProvider).autoSave, isFalse);
    expect(container.read(systemGalleryPublisherProvider).syncEnabled, isFalse);
    await container
        .read(imageSaveSettingsNotifierProvider.notifier)
        .setAutoSave(true);
    final reopened = createContainer();
    expect(reopened.read(imageSaveSettingsNotifierProvider).autoSave, isTrue);
    expect(reopened.read(systemGalleryPublisherProvider).syncEnabled, isFalse);
  });

  test('更换保存位置时记下旧位置，清除自定义位置时同样记下', () async {
    final container = createContainer();
    final notifier = container.read(imageSaveSettingsNotifierProvider.notifier);

    await notifier.setCustomPath('D:/first');
    expect(storage.getImageSavePathHistory(), isEmpty);

    await notifier.setCustomPath('D:/second');
    expect(storage.getImageSavePathHistory(), ['D:/first']);

    await notifier.setCustomPath('D:/second');
    expect(storage.getImageSavePathHistory(), ['D:/first']);

    await notifier.resetToDefault();
    expect(storage.getImageSavePathHistory(), ['D:/second', 'D:/first']);
  });

  test('未写过命名规则时沿用日期文件夹与时间-种子命名', () {
    expect(
      createContainer().read(imageSaveSettingsNotifierProvider).naming,
      ImageSaveNaming.standard,
    );
  });

  test('命名规则持久化，选回默认也写入以便同步到其他设备', () async {
    final container = createContainer();
    final notifier = container.read(imageSaveSettingsNotifierProvider.notifier);
    const custom = ImageSaveNaming(
      folderTemplate: '',
      fileNameTemplate: '{prompt}{seed|pre: s-}',
    );

    await notifier.setNaming(custom);

    expect(container.read(imageSaveSettingsNotifierProvider).naming, custom);
    expect(
      createContainer().read(imageSaveSettingsNotifierProvider).naming,
      custom,
    );
    expect(storage.getSetting<String>(StorageKeys.imageSaveFolderTemplate), '');

    await notifier.setNaming(ImageSaveNaming.standard);

    expect(
      storage.getSetting<String>(StorageKeys.imageSaveFolderTemplate),
      ImageSaveNaming.defaultFolderTemplate,
    );
    expect(
      storage.getSetting<String>(StorageKeys.imageSaveFileNameTemplate),
      ImageSaveNaming.defaultFileNameTemplate,
    );
  });
}
