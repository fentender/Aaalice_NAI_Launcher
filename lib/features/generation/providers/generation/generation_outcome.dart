import 'dart:async';
import 'dart:typed_data';

import 'generation_models.dart';

/// 工作流可以报告阶段和采样进度。
enum GenerationStage {
  preparing,
  submitting,
  queued,
  running,
  collecting,
  saving,
  ended,
}

enum GenerationSubmission { notSent, sent, unconfirmed, accepted }

typedef GenerationProgress = ({
  int currentImage,
  int totalImages,
  double progress,
});

/// 对象身份限定一次提交。电脑受理后可取得任务编号。
final class GenerationTask {
  GenerationTask({this.onStarted, this.onEnded, this.creation});
  final String? creation;

  final void Function()? onStarted;
  final void Function(GenerationOutcome)? onEnded;
  String? _remoteId;
  String? get remoteId => _remoteId;
  String? _requestId;
  String? get requestId => _requestId;
  String? get lookupId => _remoteId ?? _requestId;
  GenerationSubmission _submission = GenerationSubmission.notSent;
  GenerationSubmission get submission => _submission;
  GenerationProgress? progress;
  GenerationStage stage = GenerationStage.preparing;
  bool _started = false;
  bool get started => _started;
  GenerationOutcome? _outcome;
  GenerationOutcome? get outcome => _outcome;
  bool _cancellationRequested = false;
  bool get cancellationRequested => _cancellationRequested;
  FutureOr<void> Function()? _cancel;
  Future<void>? _cancelling;

  Future<void> bindCancel(FutureOr<void> Function() action) async {
    if (_outcome != null) return;
    _cancel = action;
    if (_cancellationRequested) await _requestCancellation(action);
  }

  bool get canCancel => _cancel != null && _outcome == null;

  Future<void> cancel() async {
    if (_outcome != null) return;
    _cancellationRequested = true;
    if (_cancel case final action?) await _requestCancellation(action);
  }

  Future<void> _requestCancellation(FutureOr<void> Function() action) =>
      _cancelling ??= Future<void>.microtask(action).whenComplete(() {
        _cancelling = null;
      });

  /// 电脑会按客户端请求编号记住首次提交，包括回执丢失的情况。
  void submitToComputer(String id) {
    _requestId = id;
    _submission = GenerationSubmission.sent;
    stage = GenerationStage.submitting;
  }

  void markUnconfirmed() {
    _submission = GenerationSubmission.unconfirmed;
  }

  void confirmComputer({String? id}) {
    _submission = GenerationSubmission.accepted;
    _remoteId = id;
    _start(GenerationStage.queued);
  }

  void start({String? id}) {
    if (id != null) {
      confirmComputer(id: id);
      return;
    }
    _start(GenerationStage.running);
  }

  void _start(GenerationStage stage) {
    if (_started || _outcome != null) return;
    _started = true;
    this.stage = stage;
    onStarted?.call();
  }

  GenerationOutcome finish(GenerationOutcome result) {
    if (_outcome != null) return _outcome!;
    _cancel = null;
    stage = GenerationStage.ended;
    _outcome = result;
    onEnded?.call(result);
    return result;
  }
}

/// 一次 generate() 调用自己的结局，调用方据此结算，不必从共享的生成状态倒推。
sealed class GenerationOutcome {
  const GenerationOutcome();

  /// 状态是否进入过 generating；进入过的结局与状态监听看到的终态一致。
  bool get enteredGeneration => false;
}

/// 已有生成在提交或进行中，这次调用没有开始。
final class GenerationBusy extends GenerationOutcome {
  const GenerationBusy();
}

/// 未登录；生成层已发布登录提示。
final class GenerationAuthRequired extends GenerationOutcome {
  const GenerationAuthRequired();
}

/// 请求发出前被本地拒绝，同一份参数重试结果相同。
final class GenerationRejected extends GenerationOutcome {
  const GenerationRejected(this.errorCode, {this.cause});

  /// 与写入生成状态的错误消息相同。
  final String errorCode;
  final FormatException? cause;
}

/// 生成间隔冷却未过。
final class GenerationCooldownActive extends GenerationOutcome {
  const GenerationCooldownActive();
}

/// 进入生成前被取消。
final class GenerationCancelledBeforeStart extends GenerationOutcome {
  const GenerationCancelledBeforeStart();
}

/// 进入生成前被取消，且已有更新的调用接管了生成。
final class GenerationSuperseded extends GenerationOutcome {
  const GenerationSuperseded();
}

/// 生成通知器已释放。
final class GenerationDisposed extends GenerationOutcome {
  const GenerationDisposed();
}

/// 已进入生成后结束。
sealed class GenerationRunEnded extends GenerationOutcome {
  const GenerationRunEnded();

  @override
  bool get enteredGeneration => true;
}

final class GenerationRunCompleted extends GenerationRunEnded {
  const GenerationRunCompleted({
    this.images = const [],
    this.previews = const [],
    this.outputs = const {},
  });

  /// 最终登记的图片包含本次自动保存回填的路径。直连预览待用户选择使用。
  final List<GeneratedImage> images;
  final List<Uint8List> previews;
  final Map<String, List<Object>> outputs;
}

final class GenerationRunFailed extends GenerationRunEnded {
  const GenerationRunFailed(this.errorMessage, {this.recoverable = false});

  final bool recoverable;

  /// 与写入生成状态的错误消息相同。
  final String errorMessage;
}

final class GenerationRunCancelled extends GenerationRunEnded {
  const GenerationRunCancelled({this.originalsDelivered = false});

  /// 后处理被取消，但原图完成事件已经发布。
  final bool originalsDelivered;
}
