import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nai_launcher/features/library/derivatives/derivative_registry.dart';
import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/core/save_naming/image_save_naming.dart';
import 'package:nai_launcher/features/library/save_naming/save_name_context.dart';
import 'package:nai_launcher/core/services/system_gallery_publisher.dart';
import 'package:nai_launcher/features/library/data/models/gallery/gallery_index_admission.dart';
import 'package:nai_launcher/features/library/screens/derivatives/derivative_copy_saver.dart';
import 'package:path/path.dart' as p;

/// 写入之后的每一步都挂起，直到用例逐一放行；
/// [holdGalleryRoot]、[holdWrites] 时取图库目录与写入本身也要等 [resolvingRoot]、[writing] 放行。
class PendingDerivativeCopySaver {
  PendingDerivativeCopySaver(
    this.kind, {
    this.holdGalleryRoot = false,
    this.holdWrites = false,
    this.galleryRootPath = galleryRoot,
  });

  static const galleryRoot = 'gallery-root';

  final DerivativeKind kind;
  final bool holdGalleryRoot;
  final bool holdWrites;
  final String? galleryRootPath;
  final rootRequested = Completer<void>();
  final writeRequested = Completer<void>();
  final resolvingRoot = Completer<void>();
  final writing = Completer<void>();
  final registering = Completer<void>();
  final copyingUsage = Completer<void>();
  final publishing = Completer<void>();
  final indexing = Completer<GalleryIndexAdmission>();
  final writeRequests = <String>[];
  final writes = <String>[];
  final writtenBytes = <Uint8List>[];
  final admissions = <List<String>>[];

  late final DerivativeCopySaver saver = DerivativeCopySaver(
    kind: kind,
    resolveGalleryRootPath: () async {
      if (holdGalleryRoot) {
        rootRequested.complete();
        await resolvingRoot.future;
      }
      return galleryRootPath;
    },
    resolveNaming: () => ImageSaveNaming.standard,
    resolveSystemGallery: () => SystemGalleryPublisher(
      syncEnabled: true,
      capabilities: PlatformCapabilities.forPlatform(TargetPlatform.android),
      writeImage: (bytes, fileName, mimeType) => publishing.future,
    ),
    registerDerivative: ({required outputPath, required sourcePath}) =>
        registering.future,
    copyFixedTagUsage: ({required sourceBytes, required outputBytes}) =>
        copyingUsage.future,
    addGalleryImages: (filePaths) {
      admissions.add(filePaths);
      return indexing.future;
    },
    writeToGallery: _write,
  );

  String outputPathFor(String fileName) => p.join(galleryRoot, fileName);

  /// 用例结束前把仍未放行的步骤按成功收尾，不留下挂起的 Future。
  void releaseAll() {
    if (!resolvingRoot.isCompleted) resolvingRoot.complete();
    if (!writing.isCompleted) writing.complete();
    if (!registering.isCompleted) registering.complete();
    if (!copyingUsage.isCompleted) copyingUsage.complete();
    if (!publishing.isCompleted) publishing.complete();
    if (!indexing.isCompleted) indexing.complete(GalleryIndexAdmission.added);
  }

  Future<String> _write({
    required String rootPath,
    required Uint8List bytes,
    required ImageSaveNaming naming,
    required SaveNameContext context,
    String? preferredFileName,
  }) async {
    final path = p.join(
      rootPath,
      preferredFileName ?? 'copy${context.fileNameSuffix}',
    );
    writeRequests.add(path);
    if (holdWrites) {
      writeRequested.complete();
      await writing.future;
    }
    writtenBytes.add(Uint8List.fromList(bytes));
    writes.add(path);
    return path;
  }
}
