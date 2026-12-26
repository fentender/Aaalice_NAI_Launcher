import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_types.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../library/providers/local_gallery_provider.dart';
import '../../../library/providers/online_gallery_provider.dart';
import '../../../queue/providers/queue_execution_provider.dart';
import '../../../queue/providers/replication_queue_provider.dart';
import '../../../generation/providers/generation/preview_selection_provider.dart';
import '../../../../app/routing/app_navigation.dart';
import '../../../../app/routing/app_routes.dart';
import '../../../../app/shell/shell_panel.dart';
import 'agent_research_instructions.dart';
import 'defined_agent_tool.dart';
import 'online_gallery_view_json.dart';
import 'toolbox_json.dart';

/// Read-only application state and authoritative navigation commands.
class ApplicationContextToolbox {
  ApplicationContextToolbox(this._ref);

  final Ref _ref;

  List<AgentTool> tools() => [_readContext(), _navigate()];

  DefinedAgentTool _readContext() => DefinedAgentTool(
    name: 'get_application_context',
    label: 'Get Application Context',
    description:
        'Read the current destination, gallery filters, selected generated image, and queue state. '
        'Optionally request character research notes instead.',
    parameters: toolboxObject(
      properties: {
        'topic': {
          'type': 'string',
          'enum': ['character_research'],
        },
      },
    ),
    executeFn: (_, args) async {
      if (args['topic'] == 'character_research') {
        return agentToolTextResult(characterResearchNotes);
      }
      final uri = _ref
          .read(appNavigationProvider)
          .routeInformationProvider
          .value
          .uri;
      final online = _ref.read(onlineGalleryNotifierProvider);
      final local = _ref.read(localGalleryNotifierProvider);
      final queue = _ref.read(replicationQueueNotifierProvider);
      final execution = _ref.read(queueExecutionNotifierProvider);
      final selectedGeneratedId = _ref.read(generationPreviewSelectionProvider);
      final generation = _ref.read(imageGenerationNotifierProvider);
      final selectedGenerated = selectedGeneratedId == null
          ? null
          : generation.findImageById(selectedGeneratedId);
      return agentToolJsonResult({
        'ok': true,
        'route': {
          'uri': uri.toString(),
          'path': uri.path,
          'query': uri.queryParameters,
          'destination': _destinationForPath(uri.path),
        },
        'platform': {
          'target': defaultTargetPlatform.name,
          'desktop': switch (defaultTargetPlatform) {
            TargetPlatform.windows ||
            TargetPlatform.macOS ||
            TargetPlatform.linux => true,
            _ => false,
          },
        },
        'online_gallery': {
          ...onlineGalleryViewJson(online),
          'visible_count': online.posts.length,
          'total': online.currentCache.total,
          'page': online.page,
          'has_more': online.hasMore,
        },
        'local_gallery': {
          'visible_count': local.currentImages.length,
          'filtered_count': local.filteredCount,
          'total_count': local.totalCount,
          'page': local.currentPage,
          'page_size': local.pageSize,
          'loading': local.isLoading || local.isPageLoading,
        },
        'selected_image': selectedGenerated == null
            ? null
            : {
                'kind': 'generated_image',
                'id': selectedGenerated.id,
                'width': selectedGenerated.width,
                'height': selectedGenerated.height,
              },
        'detail': null,
        'queue': {
          'panel_visible': _ref.read(shellPanelProvider) == ShellPanel.queue,
          'status': execution.status.name,
          'current_task_id': execution.currentTaskId,
          'pending_count': queue.tasks.length,
          'failed_count': queue.failedTasks.length,
          'completed_count': queue.completedTasks.length,
          'remaining_capacity': queue.remainingCapacity,
        },
        'destinations': _destinations.keys.toList(growable: false),
      });
    },
  );

  DefinedAgentTool _navigate() => DefinedAgentTool(
    name: 'navigate_application',
    label: 'Navigate Application',
    description:
        'Navigate the owning main application or open its queue management surface.',
    parameters: toolboxObject(
      properties: {
        'destination': {'type': 'string', 'enum': _destinations.keys.toList()},
        'settings_section': {'type': 'string', 'enum': _settingsSections},
      },
      required: const ['destination'],
    ),
    executeFn: (_, params) async {
      final destination = params['destination'] as String;
      if (destination == 'queue') {
        _ref.read(shellPanelProvider.notifier).open(ShellPanel.queue);
        return agentToolJsonResult({
          'ok': true,
          'destination': destination,
          'queue_visible': true,
        });
      }
      final path = _destinations[destination];
      if (path == null) {
        return agentToolError('unknown_destination', destination);
      }
      final section = params['settings_section'] as String?;
      if (section != null && destination != 'settings') {
        return agentToolError(
          'invalid_settings_section',
          'settings_section is valid only for the settings destination.',
        );
      }
      final target = section == null
          ? path
          : '$path?section=${Uri.encodeQueryComponent(section)}';
      final router = _ref.read(appNavigationProvider);
      router.go(target);
      return agentToolJsonResult({
        'ok': true,
        'destination': destination,
        'target_uri': target,
      });
    },
  );
}

const _settingsSections = [
  'account',
  'appearance',
  'generation',
  'storage',
  'privacy',
  'network',
  'shortcuts',
  'integrations',
  'about',
];

const _destinations = <String, String>{
  'home': AppRoutes.home,
  'generation': AppRoutes.generation,
  'local_gallery': AppRoutes.localGallery,
  'online_gallery': AppRoutes.onlineGallery,
  'settings': AppRoutes.settings,
  'prompt_config': AppRoutes.promptConfig,
  'statistics': AppRoutes.statistics,
  'tag_library': AppRoutes.tagLibraryPage,
  'queue': AppRoutes.generation,
};

String? _destinationForPath(String path) {
  for (final entry in _destinations.entries) {
    if (entry.key != 'queue' && entry.value == path) return entry.key;
  }
  return null;
}
