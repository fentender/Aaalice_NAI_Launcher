import 'package:flutter/material.dart';
import 'local_gallery/local_gallery_screen.dart';
import 'online_gallery/online_gallery_screen.dart';

/// 本地和在线仍由各自的导航分支保留搜索、筛选和滚动位置。
class AssetLibrary extends StatelessWidget {
  const AssetLibrary({super.key, required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: SafeArea(
      child: online
          ? const OnlineGalleryScreen(inAssetLibrary: true)
          : const LocalGalleryScreen(),
    ),
  );
}
