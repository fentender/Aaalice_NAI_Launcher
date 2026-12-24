import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'gallery_data_source.dart';

/// 由应用组装层提供已初始化的图库数据源。
final galleryDataSourceProvider = FutureProvider<GalleryDataSource>(
  (ref) => throw StateError('图库数据源尚未组装'),
);
