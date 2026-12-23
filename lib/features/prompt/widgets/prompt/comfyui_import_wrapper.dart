import 'package:flutter/material.dart';

import '../../../gallery/data/models/metadata/metadata_import_options.dart';

/// 用户确认导入多角色提示词后的回调（保留签名兼容调用方）。
typedef ComfyuiImportCallback =
    void Function(
      String globalPrompt,
      List<Object> characters,
      CharacterImportMode mode,
    );

/// ComfyUI 导入包装器（多角色已移除，保留包装层避免破坏调用方）
class ComfyuiImportWrapper extends StatefulWidget {
  final Widget child;
  final TextEditingController controller;
  final bool enabled;
  final CharacterImportMode initialCharacterImportMode;
  final ComfyuiImportCallback? onImport;

  const ComfyuiImportWrapper({
    super.key,
    required this.child,
    required this.controller,
    this.enabled = true,
    this.initialCharacterImportMode = CharacterImportMode.replace,
    this.onImport,
  });

  @override
  State<ComfyuiImportWrapper> createState() => _ComfyuiImportWrapperState();
}

class _ComfyuiImportWrapperState extends State<ComfyuiImportWrapper> {
  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
