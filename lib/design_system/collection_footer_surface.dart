import 'package:flutter/material.dart';

import 'theme/core/layered_surface_style.dart';
import 'theme/design_tokens.dart';
import '../shared/widgets/common/ink_host.dart';

/// 资源列表底部的分页和辅助操作容器。
class CollectionFooterSurface extends StatelessWidget {
  const CollectionFooterSurface({
    super.key,
    required this.child,
    this.surfaceKey,
  });

  final Widget child;
  final Key? surfaceKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(DesignTokens.spacingXs),
      child: Container(
        key: surfaceKey,
        width: double.infinity,
        decoration: BoxDecoration(
          color: controlSurfaceColor(Theme.of(context).colorScheme),
          borderRadius: BorderRadius.circular(10),
        ),
        child: InkHost(child: child),
      ),
    );
  }
}
