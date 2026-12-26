import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../artwork/artwork_repository.dart';
import '../../creation/agent_chat/services/creation_command.dart';
import '../../creation/application/computer_canvas.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import 'agent_memory.dart';

List<MemoryOwner> agentMemoryOwners(
  Ref ref, {
  required String? target,
  required CreationCommand? command,
}) {
  final version = artworkVersionId(target);
  final project = version == null
      ? null
      : ref.read(artworkRepositoryProvider).store.find(version);
  final computer = ref.read(localGenerationProvider);
  final pairing = computer.pairingTarget;
  final model = !computer.connected || pairing == null
      ? null
      : version == null
      ? ref.read(computerCanvasProvider).selection
      : command?.current() == true
      ? command!.describe()['model'] as String?
      : null;
  return [
    (scope: MemoryScope.user, key: '', label: ''),
    if (project != null)
      (scope: MemoryScope.project, key: project.token, label: project.name),
    if (model != null && computer.canvasChoices.containsKey(model))
      (
        scope: MemoryScope.model,
        key: sha256
            .convert(utf8.encode(jsonEncode([pairing, model])))
            .toString(),
        label: computer.canvasChoices[model]!,
      ),
  ];
}
