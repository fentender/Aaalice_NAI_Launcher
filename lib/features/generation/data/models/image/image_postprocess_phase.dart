import 'dart:typed_data';

import '../../../../../shared/image/image_preview.dart';

export '../../../../../shared/image/image_preview.dart' show ImagePostprocessPhase;

typedef ImagePostprocessor =
    Future<Uint8List> Function(
      Uint8List source,
      Future<void> cancelled,
      void Function(ImagePostprocessPhase) onPhase,
    );
