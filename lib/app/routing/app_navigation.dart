import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// 应用组装时注入正在使用的路由。工具访问同一个导航栈，无需导入页面配置。
final appNavigationProvider = Provider<GoRouter>(
  (ref) => throw StateError('应用路由尚未组装'),
);
