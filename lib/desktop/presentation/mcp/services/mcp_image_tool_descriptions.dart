const _imageContract =
    'Returns full-resolution MCP ImageContent and resource_ref. Read top-level '
    'display_markdown from structuredContent or JSON text and embed it in the '
    'final answer, not a code block or plain link. ImageContent alone is not '
    'visible display. Codex uses local display_file_markdown; Cherry Studio '
    'uses HTTP display_url_markdown. Re-fetch only missing, expired or broken '
    'display references, never regenerate. References are same-machine only; '
    'outgoing bytes follow privacy settings, originals are unchanged.';

// Hosts only lift an image out of a tool block that holds a single call.
const _ownTurn =
    ' Give this call its own turn: write text before it and after its result, '
    'or the image stays inside a merged tool block.';

/// Internal read paths and chat visibility promises do not apply to MCP hosts.
const mcpImageToolDescriptions = <String, String>{
  'get_application_context':
      'Read navigation, galleries and queue state. '
      'online_gallery is keyed like browse_online_gallery parameters; date_start, '
      'date_end, artist_hunt and quick_tag_cloud are filters only the gallery page can set.',
  'save_generated_image':
      'Export a generated image resource to one explicit destination_path '
      'inside the configured file scope. The destination must not exist and '
      'its extension must match the prepared image format. This MCP export '
      'follows Protection Mode and Remove all metadata when copying or dragging: '
      'when both are enabled the exported copy is sanitized PNG, including '
      'NAI stealth metadata removal. Use a .png destination in that case. '
      'The result reports metadata_stripped; local gallery originals remain '
      'unchanged. To display images only, prefer display_images instead of '
      'creating another saved copy.',
  'copy_generated_image_to_clipboard':
      'Copy a stable generated-image resource_ref to the system clipboard. '
      'This external mutation follows Protection Mode and Remove all metadata '
      'when copying or dragging, just like MCP image display and export. '
      'The result reports metadata_stripped. Local originals remain unchanged.',
  'get_recent_images':
      'List generation-history resource_ref handles, newest first; '
      'not image bytes or local paths. limit is required (1-20). '
      'Use display_images for requested historical images, inspect_images for analysis.',
  'display_images':
      'Retrieve 1-12 existing resource_refs for display, without generating. '
      'Use for historical images or missing, expired or broken display references. '
      'Codex includes a safe local display file by default; Cherry Studio uses '
      'the default HTTP reference. '
      '$_imageContract$_ownTurn',
  'inspect_images':
      'Retrieve 1-12 existing resource_refs for visual analysis. Do not call '
      'again for images already returned by generation or display. This does '
      'not generate, and client-controlled visibility is not guaranteed. '
      '$_imageContract',
};
