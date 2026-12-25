import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> waitForProviderState<T>(
  ProviderContainer container,
  ProviderListenable<T> provider,
  bool Function(T state) isReady,
  String failureMessage, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final ready = Completer<void>();
  final subscription = container.listen<T>(provider, (_, next) {
    if (!ready.isCompleted && isReady(next)) ready.complete();
  }, fireImmediately: true);
  try {
    await ready.future.timeout(timeout, onTimeout: () => fail(failureMessage));
  } finally {
    subscription.close();
  }
}
