#requires -Version 7.0
[CmdletBinding()]
param(
    [string[]]$Path = @(),
    [ValidateRange(1, 600)]
    [int]$TimeoutSeconds = 600,
    [ValidateRange(1, 32)]
    [int]$Concurrency = [Math]::Min(4, [Environment]::ProcessorCount),
    [switch]$NoTestAssets,
    [ValidateRange(1, 64)]
    [int]$TotalShards = 1,
    [ValidateRange(0, 63)]
    [int]$ShardIndex = 0,
    [switch]$NoPub,
    [string]$ReportPath,
    [switch]$ListOnly,
    [ValidateSet('Generation', 'Approval', 'Queue', 'Media', 'Navigation',
        'Prompt', 'Editor', 'Storage', 'CloudSync', 'Mcp', 'Update', 'Architecture')]
    [string]$Scenario
)

$ErrorActionPreference = 'Stop'
if ($ShardIndex -ge $TotalShards) {
    throw 'ShardIndex must be less than TotalShards.'
}
$env:PUB_HOSTED_URL = 'https://pub.dev'
$env:FLUTTER_STORAGE_BASE_URL = $null

$script:onWindows = $IsWindows

function Stop-ProcessTree {
    param([System.Diagnostics.Process]$Target)

    if ($null -eq $Target -or $Target.HasExited) {
        return
    }

    try {
        if ($script:onWindows) {
            & taskkill.exe /PID $Target.Id /T /F | Out-Null
        }
        else {
            $Target.Kill($true)
        }
        $Target.WaitForExit(5000) | Out-Null
    }
    catch {
        # Never let cleanup mask the timeout or exit code the caller cares about.
        Write-Warning "Failed to terminate process tree $($Target.Id): $_"
    }
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
# 用业务入口补齐单看改动文件找不到的跨模块回归；不指定时沿用原有范围。
$testPaths = @(
    switch ($Scenario) {
        Generation {
            'test/core/constants/model_capabilities_test.dart'
            'test/presentation/providers/generation/generation_params_notifier_test.dart'
            'test/presentation/providers/generation/image_workflow_controller_test.dart'
            'test/presentation/providers/generation/studio_draft_test.dart'
            'test/presentation/screens/generation/local_discovery_gateway_test.dart'
            'test/presentation/screens/generation/model_registry_test.dart'
            'test/presentation/screens/generation/showroom_redesign_test.dart'
        }
        Approval {
            'test/core/agent/permissions/agent_permission_test.dart'
            'test/presentation/agent_chat/services/agent_tool_permission_controller_test.dart'
            'test/presentation/agent_chat/services/canvas_prompt_lock_test.dart'
            'test/presentation/agent_chat/widgets/agent_chat_edit_message_test.dart'
            'test/presentation/screens/generation/model_showroom_test.dart'
        }
        Queue {
            'test/data/models/queue/replication_task_generation_snapshot_test.dart'
            'test/presentation/providers/replication_queue_startup_test.dart'
            'test/presentation/providers/queue_execution_provider_test.dart'
            'test/presentation/widgets/queue/queue_management_page_test.dart'
        }
        Media {
            'test/core/utils/image_share_sanitizer_test.dart'
            'test/core/utils/image_metadata_share_privacy_test.dart'
            'test/data/services/gallery/gallery_stream_scanner_move_test.dart'
            'test/presentation/providers/local_gallery_removed_images_test.dart'
            'test/presentation/services/image_metadata_import_workflow_test.dart'
        }
        Navigation {
            'test/presentation/screens/splash/app_bootstrap_test.dart'
            'test/presentation/router/mobile_more_panel_test.dart'
            'test/presentation/router/shell_panels_overlay_test.dart'
            'test/presentation/widgets/queue/queue_management_page_test.dart'
        }
        Prompt {
            'test/data/services/random_prompt_generator_preset_test.dart'
            'test/data/services/tag_library_io_service_import_security_test.dart'
            'test/presentation/widgets/prompt/tag_editor_session_test.dart'
            'test/presentation/widgets/prompt/prompt_weight_editing_test.dart'
            'test/presentation/widgets/prompt/tag_mode_prompt_field_test.dart'
            'test/presentation/agent_chat/services/canvas_prompt_lock_test.dart'
        }
        Editor {
            'test/presentation/widgets/image_editor/image_editor_workspace_stroke_export_test.dart'
            'test/presentation/widgets/image_editor/image_editor_workspace_transform_test.dart'
            'test/presentation/widgets/image_editor/image_editor_workspace_inpaint_layers_test.dart'
            'test/presentation/widgets/image_editor/controllers/inpaint_mask_actions_controller_test.dart'
            'test/presentation/widgets/image_editor/image_editor_controller_test.dart'
            'test/presentation/widgets/image_editor/image_editor_screen_rollback_resource_test.dart'
        }
        Storage {
            'test/core/database/datasources/gallery_data_source_batch_test.dart'
            'test/data/services/gallery/gallery_stream_scanner_move_test.dart'
            'test/data/services/inpaint_draft_file_store_test.dart'
            'test/data/services/inpaint_draft_file_repository_test.dart'
            'test/presentation/screens/generation/services/generation_result_saver_test.dart'
            'test/presentation/providers/local_gallery_removed_images_test.dart'
        }
        CloudSync {
            'test/core/cloud_sync/coordinator_test.dart'
            'test/app_cloud_restore_lifecycle_test.dart'
            'test/core/cloud_sync/snapshot_transfer_test.dart'
            'test/core/cloud_sync/bounded_transfer_scheduler_test.dart'
            'test/data/cloud_sync/verified_blob_store_test.dart'
            'test/data/cloud_sync/strict_hive_cloud_sync_adapter_test.dart'
            'test/data/cloud_sync/gallery_album_cloud_sync_adapter_test.dart'
            'test/data/cloud_sync/agent_cloud_sync_adapters_test.dart'
        }
        Mcp {
            'test/presentation/mcp/services/mcp_tool_call_pipeline_test.dart'
            'test/presentation/mcp/services/mcp_image_response_service_test.dart'
            'test/presentation/mcp/widgets/mcp_approval_banner_test.dart'
            'test/core/mcp/mcp_discovery_file_test.dart'
            'test/core/mcp/mcp_session_registry_test.dart'
            'test/core/mcp/mcp_streamable_http_transport_test.dart'
        }
        Update {
            'test/core/services/windows_update_script_test.dart'
            'test/core/services/update_check_service_test.dart'
            'test/core/services/update_installer_service_test.dart'
            'test/presentation/providers/update_provider_test.dart'
            'test/presentation/widgets/update_check_dialog_test.dart'
        }
        Architecture {
            'test/tool/layer_dependency_direction_test.dart'
            'test/tool/shared_component_guard_test.dart'
            'test/tool/hardcoded_surface_contrast_test.dart'
            'test/presentation/adaptive/responsive_ui_contract_test.dart'
            'test/main_semantics_policy_test.dart'
            'test/presentation/providers/startup_laziness_static_contract_test.dart'
        }
    }
    foreach ($item in $Path) {
        foreach ($part in ($item -split ',')) {
            if (-not [string]::IsNullOrWhiteSpace($part)) {
                $part.Trim()
            }
        }
    }
)
if ($TotalShards -gt 1 -or $ListOnly -or $Scenario) {
    # Native test sharding loads every suite before slicing its test cases.
    # Partition files first so each suite is compiled on only one CI runner.
    $discovered = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $roots = if ($testPaths.Count -eq 0) { @('test') } else { $testPaths }
    foreach ($root in $roots) {
        $rootPath = if ([IO.Path]::IsPathRooted($root)) { $root } else { Join-Path $repoRoot $root }
        $resolved = Get-Item -LiteralPath $rootPath -ErrorAction Stop
        $files = if ($resolved.PSIsContainer) {
            Get-ChildItem -LiteralPath $resolved.FullName -Recurse -File -Filter '*_test.dart'
        } else {
            @($resolved)
        }
        foreach ($file in $files) {
            $relative = [IO.Path]::GetRelativePath($repoRoot, $file.FullName).Replace('\', '/')
            [void]$discovered.Add($relative)
        }
    }
    [string[]]$ordered = @($discovered)
    [Array]::Sort($ordered, [StringComparer]::Ordinal)
    $testPaths = @(for ($index = $ShardIndex; $index -lt $ordered.Count; $index += $TotalShards) {
        $ordered[$index]
    })
    if ($testPaths.Count -eq 0) { throw 'No test files were selected for this shard.' }
}
if ($ListOnly) {
    $testPaths
    exit 0
}
$flutterCommand = Get-Command flutter -ErrorAction Stop
$flutterArguments = @(
    'test'
    '--reporter=compact'
    "--concurrency=$Concurrency"
)
if ($NoPub) {
    $flutterArguments += '--no-pub'
}
$reportFile = $null
if (-not [string]::IsNullOrWhiteSpace($ReportPath)) {
    $reportFile = if ([IO.Path]::IsPathRooted($ReportPath)) {
        $ReportPath
    } else {
        Join-Path $repoRoot $ReportPath
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $reportFile) | Out-Null
}
if ($NoTestAssets) {
    $flutterArguments += '--no-test-assets'
}

# Flutter's Windows launcher is a batch file. Keep each invocation below the
# command-line limit while sharing one watchdog budget across the whole shard.
$batches = [System.Collections.Generic.List[object]]::new()
$batch = [System.Collections.Generic.List[string]]::new()
$argumentLength = 0
foreach ($testPath in $testPaths) {
    if ($batch.Count -gt 0 -and $argumentLength + $testPath.Length + 3 -gt 6000) {
        $batches.Add($batch.ToArray())
        $batch.Clear()
        $argumentLength = 0
    }
    $batch.Add(('"{0}"' -f $testPath))
    $argumentLength += $testPath.Length + 3
}
if ($batch.Count -gt 0 -or $batches.Count -eq 0) { $batches.Add($batch.ToArray()) }

Push-Location $repoRoot
$process = $null
$watch = [Diagnostics.Stopwatch]::StartNew()
$exitCode = 0
try {
    for ($index = 0; $index -lt $batches.Count; $index++) {
        $remaining = ($TimeoutSeconds * 1000) - $watch.ElapsedMilliseconds
        if ($remaining -le 0) { throw "Flutter tests exceeded the hard limit of $TimeoutSeconds seconds." }
        $arguments = @($flutterArguments) + @($batches[$index])
        if ($reportFile) {
            $batchReport = if ($batches.Count -eq 1) { $reportFile } else { "$reportFile.batch-$index.json" }
            $arguments += ('"--file-reporter=json:{0}"' -f $batchReport)
        }
        Write-Host "Running test batch $($index + 1)/$($batches.Count) (shard $ShardIndex/$TotalShards)..."
        $process = Start-Process `
            -FilePath $flutterCommand.Source `
            -ArgumentList $arguments `
            -NoNewWindow `
            -PassThru
        if (-not $process.WaitForExit([int]$remaining)) {
            Stop-ProcessTree -Target $process
            throw "Flutter tests exceeded the hard limit of $TimeoutSeconds seconds; the entire process tree was terminated."
        }
        if ($process.ExitCode -ne 0) { $exitCode = $process.ExitCode }
    }
    exit $exitCode
}
finally {
    Stop-ProcessTree -Target $process
    Pop-Location
}
