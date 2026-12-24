import 'dart:collection';
import 'dart:io';

import '../../core/utils/app_logger.dart';
import '../../core/utils/log_url_redaction.dart';

/// 系统代理 HTTP 覆盖类
///
/// 通过 [HttpOverrides.global] 注入，实现全局代理配置。
/// 该类会拦截所有基于 [dart:io.HttpClient] 的网络请求，
/// 包括 Dio 和 CachedNetworkImage。
class SystemProxyHttpOverrides extends HttpOverrides {
  /// 代理配置字符串
  String _proxyString;
  final LinkedHashSet<String> _loggedRoutes = LinkedHashSet<String>();

  /// 构造函数
  ///
  /// [proxyString] 格式为 "PROXY host:port" 或 "DIRECT"
  SystemProxyHttpOverrides(this._proxyString);

  static String? get appliedProxyAddress {
    final overrides = HttpOverrides.current;
    if (overrides is! SystemProxyHttpOverrides) return null;
    final route = overrides._proxyString;
    return route == 'DIRECT' ? null : route.substring(6);
  }

  /// 启动与设置修改共用同一个路由对象，让已有客户端的新请求也跟随设置。
  static void applyProxyAddress(String? proxyAddress) {
    final address = proxyAddress?.trim();
    final route = address == null || address.isEmpty
        ? 'DIRECT'
        : 'PROXY $address';
    final overrides = HttpOverrides.current;
    if (overrides is SystemProxyHttpOverrides) {
      if (overrides._proxyString != route) {
        overrides._proxyString = route;
        overrides._loggedRoutes.clear();
      }
    } else {
      HttpOverrides.global = SystemProxyHttpOverrides(route);
    }
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (uri) {
      final proxy = _proxyString;
      final route = '${uri.host}:${uri.port}';
      if (_loggedRoutes.add('${uri.scheme}://$route')) {
        AppLogger.d(() {
          final destination = proxy == 'DIRECT'
              ? 'DIRECT'
              : 'PROXY ${formatProxyAddressForLog(proxy.substring(6))}';
          return 'Proxy route: $route -> $destination';
        }, 'PROXY');
        if (_loggedRoutes.length > 64) {
          _loggedRoutes.remove(_loggedRoutes.first);
        }
      }
      return proxy;
    };
    return client;
  }
}
