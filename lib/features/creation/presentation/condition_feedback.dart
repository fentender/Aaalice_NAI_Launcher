import '../../../l10n/app_localizations.dart';
import '../application/canvas_model_operations.dart' show CreationEditResult;
import '../domain/creation_lora_choices.dart';

extension CreationEditFeedback on CreationEditResult {
  String? localizedReason(AppLocalizations l) {
    final error = conditionError;
    return error == null ? reason : conditionFeedback(l, error);
  }
}

String conditionFeedback(AppLocalizations l, FormatException error) {
  return switch (error) {
    LoraResourceChanged(displayName: final name?) =>
      l.loraPicker_namedResourceChanged(name),
    LoraResourceChanged() => l.loraPicker_resourceChanged,
    _ => error.message,
  };
}
