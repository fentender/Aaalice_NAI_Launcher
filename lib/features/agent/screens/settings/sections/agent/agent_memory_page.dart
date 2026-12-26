import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../../../../core/utils/app_logger.dart';
import '../../../../../../design_system/components/themed_confirm_dialog.dart';
import '../../../../../../design_system/feedback/app_state_view.dart';
import '../../../../../../l10n/app_localizations.dart';
import '../../../../../../shared/utils/localization_extension.dart';
import '../../../../memory/agent_memory.dart';
import '../../../../memory/agent_memory_store.dart';

class AgentMemoryPage extends ConsumerStatefulWidget {
  const AgentMemoryPage({super.key});

  @override
  ConsumerState<AgentMemoryPage> createState() => _AgentMemoryPageState();
}

class _AgentMemoryPageState extends ConsumerState<AgentMemoryPage> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.agentMemory_title)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ref
                .watch(agentMemoryStoreProvider)
                .when(
                  loading: () => AppStateView.loading(title: l.common_loading),
                  error: (error, stackTrace) =>
                      _loadError(l, error, stackTrace),
                  data: (store) => Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: SearchBar(
                          leading: const Icon(Icons.search),
                          hintText: l.agentMemory_search,
                          elevation: const WidgetStatePropertyAll(0),
                          side: const WidgetStatePropertyAll(BorderSide.none),
                          onChanged: (query) => setState(() => _query = query),
                        ),
                      ),
                      Expanded(
                        child: ValueListenableBuilder(
                          valueListenable: store.changes,
                          builder: (context, _, _) => _list(context, store),
                        ),
                      ),
                    ],
                  ),
                ),
          ),
        ),
      ),
    );
  }

  Widget _list(BuildContext context, AgentMemoryStore store) {
    final l = context.l10n;
    final List<MemoryEntry> entries;
    try {
      entries = store.list(_query);
    } on SqliteException catch (error, stackTrace) {
      return _loadError(l, error, stackTrace);
    } on FileSystemException catch (error, stackTrace) {
      return _loadError(l, error, stackTrace);
    }
    if (entries.isEmpty) {
      return AppStateView.empty(
        icon: Icons.bookmark_border,
        title: _query.trim().isEmpty
            ? l.agentMemory_empty
            : l.agentMemory_noResults,
        message: _query.trim().isEmpty ? l.agentMemory_emptyHint : null,
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        return ListTile(
          title: Text(
            entry.topic,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(entry.content, maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              Text(
                _metadata(l, entry),
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => _MemoryEditor(initial: entry, store: store),
            ),
          ),
        );
      },
    );
  }

  Widget _loadError(AppLocalizations l, Object error, StackTrace stackTrace) {
    AppLogger.e('Load Agent memory failed', error, stackTrace, 'AgentMemory');
    return AppStateView.error(
      title: l.agentMemory_loadFailed,
      actionLabel: l.common_retry,
      onAction: () => ref.invalidate(agentMemoryStoreProvider),
    );
  }
}

class _MemoryEditor extends StatefulWidget {
  const _MemoryEditor({required this.initial, required this.store});

  final MemoryEntry initial;
  final AgentMemoryStore store;

  @override
  State<_MemoryEditor> createState() => _MemoryEditorState();
}

class _MemoryEditorState extends State<_MemoryEditor> {
  late final _topic = TextEditingController(text: widget.initial.topic);
  late final _content = TextEditingController(text: widget.initial.content);
  String? _error;

  @override
  void dispose() {
    _topic.dispose();
    _content.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.agentMemory_edit)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(_metadata(l, widget.initial)),
                const SizedBox(height: 16),
                TextField(
                  controller: _topic,
                  maxLength: 100,
                  decoration: InputDecoration(labelText: l.agentMemory_topic),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _content,
                  minLines: 4,
                  maxLines: 9,
                  maxLength: 1200,
                  decoration: InputDecoration(labelText: l.agentMemory_content),
                ),
                if (_error case final error?)
                  Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: _delete,
                      child: Text(l.common_delete),
                    ),
                    FilledButton(onPressed: _save, child: Text(l.common_save)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _save() => _change(() {
    widget.store.update(
      widget.initial.version,
      topic: _topic.text,
      content: _content.text,
      source: MemorySource.userEdited,
    );
  });

  Future<void> _delete() async {
    final confirmed = await ThemedConfirmDialog.showDelete(
      context: context,
      itemName: widget.initial.topic,
    );
    if (confirmed && mounted) {
      _change(() => widget.store.delete(widget.initial.version));
    }
  }

  void _change(VoidCallback action) {
    final l = context.l10n;
    try {
      action();
      Navigator.of(context).pop();
    } on MemoryRejection catch (error) {
      setState(
        () => _error = switch (error.code) {
          'invalid_memory_text' => l.agentMemory_required,
          'private_memory_text' => l.agentMemory_privateText,
          'duplicate_memory' => l.agentMemory_duplicate,
          _ => l.agentMemory_changed,
        },
      );
    } on SqliteException catch (error, stackTrace) {
      _writeFailed(error, stackTrace);
    } on FileSystemException catch (error, stackTrace) {
      _writeFailed(error, stackTrace);
    }
  }

  void _writeFailed(Object error, StackTrace stackTrace) {
    AppLogger.e('Change Agent memory failed', error, stackTrace, 'AgentMemory');
    setState(() => _error = context.l10n.agentMemory_writeFailed);
  }
}

String _metadata(AppLocalizations l, MemoryEntry entry) {
  final scope = switch (entry.owner.scope) {
    MemoryScope.user => l.agentMemory_user,
    MemoryScope.model => l.agentMemory_model,
    MemoryScope.project => l.agentMemory_project,
  };
  final label = entry.owner.label;
  final subject = label.isNotEmpty || entry.owner.scope != MemoryScope.project
      ? label
      : entry.owner.key.substring(0, 8);
  final category = switch (entry.category) {
    MemoryCategory.preference => l.agentMemory_preference,
    MemoryCategory.modelExperience => l.agentMemory_modelExperience,
    MemoryCategory.projectSetting => l.agentMemory_projectSetting,
    MemoryCategory.feedback => l.agentMemory_feedback,
  };
  final source = switch (entry.source) {
    MemorySource.explicit => l.agentMemory_explicit,
    MemorySource.learned => l.agentMemory_learned,
    MemorySource.userEdited => l.agentMemory_userEdited,
  };
  return [
    subject.isEmpty ? scope : '$scope / $subject',
    category,
    source,
  ].join(' · ');
}
