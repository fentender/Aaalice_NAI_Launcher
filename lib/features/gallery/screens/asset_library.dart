import 'package:flutter/material.dart';
import 'package:nai_launcher/shared/themes/creation_theme.dart';
import 'local_gallery/local_gallery_screen.dart';
import 'online_gallery/online_gallery_screen.dart';

/// 本地和在线仍由各自的导航分支保留搜索、筛选和滚动位置。
class AssetLibrary extends StatelessWidget {
  const AssetLibrary({super.key, required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) {
    final theme = CreationTheme.of(context);
    return Theme(
      data: theme,
      child: Material(
        color: theme.colorScheme.surface,
        child: SafeArea(
          child: online
              ? const OnlineGalleryScreen(inAssetLibrary: true)
              : const LocalGalleryScreen(),
        ),
      ),
    );
  }
}
