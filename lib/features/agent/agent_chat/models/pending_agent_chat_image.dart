import 'package:flutter/foundation.dart';

@immutable
class PendingAgentChatImage {
  const PendingAgentChatImage({
    required this.name,
    required this.bytes,
    required this.mimeType,
  });

  final String name;
  final Uint8List bytes;
  final String mimeType;
}
