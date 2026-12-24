import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import '../../../features/agent/agent/resources/agent_chat_resource_drag_format.dart';
import '../../../features/agent/agent/resources/agent_chat_resource_reference.dart';
import '../../../features/agent/agent_chat/services/agent_resource_resolver.dart';
import '../../../shared/utils/card_drag_format.dart';
import '../../../shared/utils/dropped_file_reader.dart';
import '../../../features/library/utils/gallery_drop_reader.dart' show galleryInternalDragPathFromLocalData;
import '../../../shared/utils/localization_extension.dart';

export '../../../shared/utils/dropped_file_reader.dart' show DroppedFileData;

final cardDropFormats = [
  cardDragFormat,
  agentChatResourceDragFormat,
  ...Formats.standardFormats,
];

class CardDropPolicy {
  const CardDropPolicy({
    this.allowMultiple = true,
    this.allowVibes = false,
    this.allowPreciseReferences = true,
    this.allowPreciseReferenceFiles = false,
  });
  final bool allowMultiple;
  final bool allowVibes;
  final bool allowPreciseReferences;
  final bool allowPreciseReferenceFiles;

  bool accepts(Iterable<DropItem> items) {
    if (items.isEmpty || (!allowMultiple && items.length != 1)) return false;
    return items.every((item) {
      final reference = decodeLocalAgentResource(item.localData);
      if (reference != null) {
        return switch (reference.kind) {
          AgentChatResourceKind.vibeLibraryEntry => allowVibes,
          AgentChatResourceKind.preciseRefLibraryEntry =>
            allowPreciseReferences,
          AgentChatResourceKind.tagLibraryEntry ||
          AgentChatResourceKind.fixedTag => false,
          _ => true,
        };
      }
      if (galleryInternalDragPathFromLocalData(item.localData) != null) {
        return true;
      }
      return Formats.standardFormats.any(item.canProvide);
    });
  }
}

class CardDroppedResource {
  const CardDroppedResource({this.file, this.vibe, this.preciseReference});
  final DroppedFileData? file;
  final Object? vibe;
  final Object? preciseReference;

  DroppedFileData get image {
    final value = file;
    if (value == null || vibe != null) {
      throw StateError('This target requires an image');
    }
    return value;
  }
}

final cardDropReaderProvider = Provider(CardDropReader.new);

class CardDropReader {
  CardDropReader(Ref ref) : _resolver = AgentResourceResolver(ref);
  final AgentResourceResolver _resolver;

  Future<CardDroppedResource> read(DropItem item) async {
    final reference = decodeLocalAgentResource(item.localData);
    if (reference?.kind == AgentChatResourceKind.vibeLibraryEntry) {
      throw StateError('Vibe is unavailable: ${reference!.resourceId}');
    }
    if (reference?.kind == AgentChatResourceKind.preciseRefLibraryEntry) {
      throw StateError(
        'Precise reference is unavailable: ${reference!.resourceId}',
      );
    }
    final path = galleryInternalDragPathFromLocalData(item.localData);
    if (path != null) {
      return CardDroppedResource(
        file: DroppedFileData(
          bytes: await File(path).readAsBytes(),
          fileName: p.basename(path),
          sourcePath: path,
        ),
      );
    }
    if (reference != null) {
      final resolved = await _resolver.resolve(reference);
      final bytes = resolved?.bytes;
      if (bytes == null || bytes.isEmpty) {
        throw StateError('Image is unavailable: ${reference.resourceId}');
      }
      final extension = _detectImageExtension(bytes);
      return CardDroppedResource(
        file: DroppedFileData(
          bytes: bytes,
          fileName: '${reference.resourceId}$extension',
          sourcePath: resolved?.filePath,
        ),
      );
    }
    throw StateError('This item is not an internal card resource');
  }

  static String _detectImageExtension(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return '.jpg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return '.webp';
    }
    return '.png';
  }
}

/// Issues every native read before returning; await the result only after the
/// drop callback has been released (see `releaseNativeDropCallback`).
/// Every member must resolve before the caller starts any business mutation.
Future<List<CardDroppedResource>> readCardDrop(
  BuildContext context,
  Iterable<DropItem> items, {
  CardDropPolicy policy = const CardDropPolicy(),
}) {
  final snapshot = List<DropItem>.unmodifiable(items);
  if (!policy.accepts(snapshot)) {
    throw StateError(context.l10n.cardDrop_unsupported);
  }
  CardDropReader? internalReader;
  Future<CardDroppedResource> readInternal(DropItem item) {
    final CardDropReader reader =
        internalReader ??
        ProviderScope.containerOf(
          context,
          listen: false,
        ).read(cardDropReaderProvider);
    internalReader = reader;
    return reader.read(item);
  }

  return Future.wait([
    for (final item in snapshot)
      if (decodeLocalAgentResource(item.localData) != null ||
          galleryInternalDragPathFromLocalData(item.localData) != null)
        readInternal(item)
      else
        _readExternal(item, policy),
  ]);
}

Future<CardDroppedResource> _readExternal(
  DropItem item,
  CardDropPolicy policy,
) async {
  final reader = item.dataReader;
  if (reader == null) throw StateError('Drop reader is unavailable');
  final file = await DroppedFileReader.read(
    reader,
    allowVibeFiles: policy.allowVibes,
    allowPreciseReferenceFiles: policy.allowPreciseReferenceFiles,
    logTag: 'CardDrop',
  );
  if (file == null || file.bytes.isEmpty) {
    throw StateError('Drop item has no readable contents');
  }
  return CardDroppedResource(file: file);
}
