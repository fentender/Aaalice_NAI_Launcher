import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design_system/collection_controls.dart';
import '../../../design_system/components/compact_icon_button.dart';
import '../../../design_system/feedback/app_state_view.dart';
import '../../../design_system/page_top_bar.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../design_system/components/themed_dropdown.dart';
import '../../../infrastructure/gateway/local_model_resource.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import 'lora_recommendations.dart';

class ModelRegistryPage extends ConsumerStatefulWidget {
  const ModelRegistryPage({super.key});

  @override
  ConsumerState<ModelRegistryPage> createState() => _ModelRegistryPageState();
}

class _ModelRegistryPageState extends ConsumerState<ModelRegistryPage> {
  final _searchController = TextEditingController();
  String _query = '';
  String _family = '';
  String _state = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final resources = pc.registry;
    final families = resources.map((item) => item.family).toSet().toList()
      ..sort();
    final displayed = resources
        .where(
          (item) =>
              (_family.isEmpty || _family == item.family) &&
              (_state.isEmpty || _state == item.state) &&
              item.name.toLowerCase().contains(_query),
        )
        .toList();
    final available = pc.connected && !pc.busy && !pc.hasJob;
    return Scaffold(
      appBar: PageTopBar(
        context: context,
        title: l.registry_title,
        actions: [
          CompactIconButton(
            tooltip: l.common_refresh,
            onPressed: available ? pc.refresh : null,
            icon: Icons.refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.all(16),
                  sliver: SliverToBoxAdapter(
                    child: _filters(families, pc.connected),
                  ),
                ),
                if (displayed.isEmpty)
                  SliverToBoxAdapter(
                    child: AppStateView.empty(title: l.showroom_empty),
                  ),
                SliverList.builder(
                  itemCount: displayed.length,
                  itemBuilder: (context, index) => _RegistryTile(
                    key: ValueKey(displayed[index].id),
                    resource: displayed[index],
                    choices: pc.canvasChoices,
                    available: available,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filters(List<String> families, bool connected) {
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (!connected) Text(l.showroom_cachedOffline),
        CollectionSearchField(
          controller: _searchController,
          hintText: l.registry_search,
          labelText: l.registry_search,
          clearTooltip: l.common_clear,
          onChanged: (value) =>
              setState(() => _query = value.trim().toLowerCase()),
        ),
        _filter(l.registry_architecture, _family, {
          for (final family in {...families, if (_family.isNotEmpty) _family})
            if (family.isNotEmpty) family: family,
        }, (value) => setState(() => _family = value)),
        _filter(l.registry_status, _state, {
          'ready': l.registry_ready,
          'component': l.registry_component,
          'unavailable': l.registry_unavailable,
        }, (value) => setState(() => _state = value)),
      ],
    );
  }

  Widget _filter(
    String label,
    String value,
    Map<String, String> options,
    ValueChanged<String> change,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(label),
      ThemedDropdown<String>(
        value: value,
        onChanged: (next) => change(next!),
        items: [
          DropdownMenuItem(value: '', child: Text(context.l10n.showroom_all)),
          for (final entry in options.entries)
            DropdownMenuItem(value: entry.key, child: Text(entry.value)),
        ],
      ),
    ],
  );
}

class _RegistryTile extends StatelessWidget {
  const _RegistryTile({
    super.key,
    required this.resource,
    required this.choices,
    required this.available,
  });
  final LocalModelResource resource;
  final Map<String, String> choices;
  final bool available;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final state = switch (resource.state) {
      'ready' => l.registry_ready,
      'component' => l.registry_component,
      'unavailable' => l.registry_unavailable,
      _ => resource.state,
    };
    final kind = switch (resource.kind) {
      'checkpoint' => l.registry_checkpoint,
      'diffusion' => l.registry_diffusion,
      'upscaler' => l.image_upscale,
      'component' => l.registry_component,
      'lora' => 'LoRA',
      _ => resource.kind,
    };
    return ExpansionTile(
      title: Text(resource.name),
      subtitle: Text(
        [kind, resource.family, state].where((s) => s.isNotEmpty).join(' · '),
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        if (resource.reason.isNotEmpty) Text(resource.reason),
        if (resource.recommendations case final tips?)
          LoraRecommendationPanel(id: resource.id, tips: tips),
        if (resource.models.isNotEmpty) ...[
          Text(
            l.registry_models,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final model in resource.models)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(choices[model] ?? model),
              trailing: const Icon(Icons.chevron_right),
              enabled:
                  available &&
                  resource.state != 'unavailable' &&
                  choices.containsKey(model),
              onTap: () => Navigator.pop(context, model),
            ),
        ],
      ],
    );
  }
}
