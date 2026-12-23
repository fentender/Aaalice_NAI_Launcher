/// 提取本次放大或导出的显式目标路径供审批卡显示。
List<String> preparedFileTargets(String toolName, Map<String, dynamic> args) {
  if (toolName == 'upscale_image') {
    final savePath = args['save_path'];
    return savePath is String && savePath.trim().isNotEmpty
        ? [savePath.trim()]
        : const [];
  }
  if (toolName == 'save_generated_image') {
    final destination = args['destination_path'];
    return destination is String && destination.isNotEmpty
        ? [destination]
        : const [];
  }
  return const [];
}
