#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$runner = Join-Path $PSScriptRoot 'run_flutter_tests.ps1'

function Read-Shard([int]$Index, [string[]]$Roots = @()) {
    $arguments = @('-NoProfile', '-File', $runner, '-ListOnly', '-TotalShards', 6, '-ShardIndex', $Index)
    if ($Roots.Count -gt 0) { $arguments += '-Path', ($Roots -join ',') }
    $result = @(& pwsh @arguments)
    if ($LASTEXITCODE -ne 0) { throw "Shard discovery failed: $Index" }
    return $result
}

$expected = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'test') -Recurse -File -Filter '*_test.dart' |
    ForEach-Object { [IO.Path]::GetRelativePath($repoRoot, $_.FullName).Replace('\', '/') })
$seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$counts = @()
for ($index = 0; $index -lt 6; $index++) {
    $files = @(Read-Shard $index)
    $counts += $files.Count
    foreach ($file in $files) {
        if (-not $seen.Add($file)) { throw "Test assigned to multiple shards: $file" }
    }
}
if (-not $seen.SetEquals([string[]]$expected)) { throw 'Shards do not cover every test file exactly once.' }
if (($counts | Measure-Object -Maximum).Maximum - ($counts | Measure-Object -Minimum).Minimum -gt 1) {
    throw 'File counts are not balanced across shards.'
}
$first = @(Read-Shard 0)
$overlapping = @(Read-Shard 0 @('test', 'test/tool'))
if (($first -join "`n") -cne ($overlapping -join "`n")) {
    throw 'Overlapping roots changed deterministic shard membership.'
}
Write-Host "Verified $($seen.Count) test files occur exactly once across six shards: $($counts -join ', ')."

# 关键流程横跨多个目录。额外指定同一文件时只执行一次，其他文件仍可追加。
foreach ($case in @{
    Generation = 'test/presentation/providers/generation/image_workflow_controller_test.dart'
    Approval = 'test/presentation/screens/generation/model_showroom_test.dart'
    Queue = 'test/presentation/providers/queue_execution_provider_test.dart'
    Media = 'test/core/utils/image_share_sanitizer_test.dart'
    Navigation = 'test/presentation/widgets/queue/queue_management_page_test.dart'
    Prompt = 'test/data/services/random_prompt_generator_preset_test.dart'
    Editor = 'test/presentation/widgets/image_editor/image_editor_workspace_stroke_export_test.dart'
    Storage = 'test/core/database/datasources/gallery_data_source_batch_test.dart'
    CloudSync = 'test/core/cloud_sync/coordinator_test.dart'
    Mcp = 'test/presentation/mcp/services/mcp_tool_call_pipeline_test.dart'
    Update = 'test/core/services/windows_update_script_test.dart'
    Architecture = 'test/tool/layer_dependency_direction_test.dart'
}.GetEnumerator()) {
    $scenario = $case.Key
    $anchor = $case.Value
    $selected = @(& pwsh -NoProfile -File $runner -ListOnly -Scenario $scenario)
    if ($LASTEXITCODE -ne 0 -or $anchor -notin $selected) {
        throw "$scenario is missing its primary regression: $anchor"
    }
    $extra = 'test/app_test.dart'
    $combined = @(& pwsh -NoProfile -File $runner -ListOnly -Scenario $scenario -Path "$anchor,$extra")
    if ($LASTEXITCODE -ne 0 -or $extra -notin $combined -or
        @($combined | Where-Object { $_ -eq $anchor }).Count -ne 1) {
        throw "$scenario did not merge explicit test files correctly."
    }
    Write-Host "$scenario verified with $($selected.Count) test files."
}
