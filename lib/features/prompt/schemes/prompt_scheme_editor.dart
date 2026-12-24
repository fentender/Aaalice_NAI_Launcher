import 'package:flutter/material.dart';
import '../../../design_system/page_top_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../infrastructure/storage/secure_storage_service.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../app/composition/creation_feedback.dart';
import '../../artwork/screens/generation/prompt_dictionary_presets.dart';
import '../../artwork/screens/generation/studio_editor.dart';
import '../domain/studio_draft.dart';
import '../domain/studio_selection.dart';
import 'prompt_scheme_source.dart';
import 'prompt_scheme_store.dart';
import 'prompt_scheme_sheet.dart';

class PromptSchemeEditor extends ConsumerStatefulWidget {
  const PromptSchemeEditor({super.key, this.scheme});
  final PromptScheme? scheme;

  @override
  ConsumerState<PromptSchemeEditor> createState() => _PromptSchemeEditorState();
}

class _PromptSchemeEditorState extends ConsumerState<PromptSchemeEditor> {
  late final original = widget.scheme;
  late final name = TextEditingController(text: original?.name);
  late final notes = TextEditingController(text: original?.notes);
  late final categories = <String>{...?original?.categories};
  late StudioDraft draft = original?.draft ?? StudioDraft(const ['', '']);
  bool saving = false;

  @override
  void dispose() {
    name.dispose();
    notes.dispose();
    super.dispose();
  }

  Future<void> editPrompts() async {
    final resources = StudioResources(
      ref.read(secureStorageServiceProvider),
      0,
    );
    if (!await saveCreation(context, resources.load) || !mounted) return;
    final source = dictionaryPresetContext(
      ref,
      hidden: resources.hidden,
      model: original?.settings?.importableModel,
    );
    final next = await Navigator.of(context).push<StudioDraft>(
      MaterialPageRoute(
        builder: (_) => StudioEditor.preset(source: source, initial: draft),
      ),
    );
    if (mounted && next != null) setState(() => draft = next);
  }

  Future<void> submit() async {
    setState(() => saving = true);
    final store = ref.read(promptSchemeShelfProvider.notifier);
    final id = original?.id ?? const Uuid().v4();
    final saved = await saveCreation(
      context,
      () => original == null
          ? store.save(
              PromptScheme(
                id: id,
                name: name.text.trim(),
                draft: draft,
                notes: notes.text,
                categories: Set.unmodifiable(categories),
              ),
            )
          : store.update(
              id,
              (scheme) => scheme.copyWith(
                name: name.text.trim(),
                notes: notes.text,
                draft: draft,
                categories: Set.unmodifiable(categories),
              ),
            ),
    );
    if (!mounted) return;
    setState(() => saving = false);
    if (saved) Navigator.pop(context, id);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final shelf = ref.watch(promptSchemeShelfProvider);
    final summary = draft.fields
        .where((field) => field.trim().isNotEmpty)
        .firstOrNull;
    return PopScope(
      canPop: !saving,
      child: Scaffold(
        appBar: PageTopBar(
          context: context,
          title: original == null ? l.scheme_new : l.common_edit,
          actions: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: FilledButton(
                onPressed:
                    saving || name.text.trim().isEmpty || !hasSchemePrompt(draft)
                    ? null
                    : submit,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                child: Text(saving ? l.common_saving : l.common_save),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextField(
                controller: name,
                decoration: InputDecoration(labelText: l.tagLibrary_name),
                onChanged: (_) => setState(() {}),
              ),
              if (shelf.categories.isNotEmpty)
                SchemeCategories(
                  categories: shelf.categories,
                  selected: categories,
                  onChanged: (id) => setState(() {
                    if (!categories.remove(id)) categories.add(id);
                  }),
                ),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.edit_outlined),
                title: Text(l.scheme_prompts),
                subtitle: summary == null
                    ? null
                    : Text(
                        summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                trailing: const Icon(Icons.chevron_right),
                onTap: saving ? null : editPrompts,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: notes,
                maxLines: 4,
                minLines: 2,
                decoration: InputDecoration(labelText: l.scheme_notes),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
