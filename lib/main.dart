import 'dart:async';
import 'app/bootstrap/bootstrap.dart';
import 'core/utils/app_error_reporter.dart';

void main() {
  final bootstrap = runZonedGuarded<Future<void>>(bootstrapApplication, (
    error,
    stackTrace,
  ) {
    AppErrorReporter.reportError(
      error,
      stackTrace,
      source: 'runZonedGuarded',
      fatal: true,
    );
  });
  if (bootstrap != null) {
    unawaited(bootstrap);
  }
}
