import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/storage_keys.dart';
import '../../../infrastructure/storage/local_storage_service.dart';

typedef QueueStatusRetrySettings = ({int count, double interval});

final queueStatusRetrySettingsProvider =
    NotifierProvider<
      QueueStatusRetrySettingsNotifier,
      QueueStatusRetrySettings
    >(QueueStatusRetrySettingsNotifier.new);

/// 队列仅重试读取已有任务的状态，次数按连续查询失败计算。
class QueueStatusRetrySettingsNotifier
    extends Notifier<QueueStatusRetrySettings> {
  static const minCount = 1;
  static const maxCount = 30;
  static const minInterval = 0.5;
  static const maxInterval = 10.0;
  static const intervalStep = 0.5;

  Future<void> _writes = Future<void>.value();

  @override
  QueueStatusRetrySettings build() =>
      _read(ref.watch(localStorageServiceProvider));

  Future<void> setCount(int count) =>
      _persist(StorageKeys.queueRetryCount, count.clamp(minCount, maxCount));

  Future<void> setInterval(double interval) => _persist(
    StorageKeys.queueRetryInterval,
    interval.clamp(minInterval, maxInterval).toDouble(),
  );

  QueueStatusRetrySettings _read(LocalStorageService storage) => (
    count: storage.getSetting<int>(StorageKeys.queueRetryCount) ?? 10,
    interval: storage.getSetting<double>(StorageKeys.queueRetryInterval) ?? 1.0,
  );

  Future<void> _persist<T>(String key, T value) {
    final storage = ref.read(localStorageServiceProvider);
    final operation = _writes.then<void>((_) async {
      await storage.setSetting(key, value);
      if (ref.mounted) state = _read(storage);
    });
    // 单次持久化失败交给调用方反馈，之后的设置仍依次写入。
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }
}
