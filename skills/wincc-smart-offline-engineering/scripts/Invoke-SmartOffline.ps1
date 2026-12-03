# SPDX-License-Identifier: MIT
<#
.SYNOPSIS
Inspect, prepare, verify or run bounded SMART V5 offline operations.
.DESCRIPTION
Inspect and VerifyPrepared only read files. Prepare copies a project, optional
specification and toolkit into a fresh workspace. Generate, Preflight, Inventory,
Diff and Patch use isolated LocalDB on another copy. RunPrepared resumes staging
after verifying both original and staged file sets, specification and toolkit.
Inventory includes bounded resource identities, consumers and contract discovery.
Patch specifications also select same-size unique embedded PNG replacement,
single-language existing owned Text, or a TextList label with an explicit complete
SymbolicIO consumer set. PNG bytes are canonical Base64 inside the hashed spec.
.EXAMPLE
.\Invoke-SmartOffline.ps1 -Help
.EXAMPLE
.\Invoke-SmartOffline.ps1 -TemplatePath $snapshot -SpecPath $layout -InstallRoot $installation
.EXAMPLE
.\Invoke-SmartOffline.ps1 -Mode Prepare -SavedAndClosed -TemplatePath $snapshot -SpecPath $layout -WorkRoot $newWork -WhatIf
#>
[CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='Low')]
param(
    [ValidateSet('Inspect','Prepare','VerifyPrepared','RunPrepared','Generate','Preflight','Inventory','Diff','Patch')][string]$Mode='Inspect',
    [ValidateSet('Generate','Preflight','Inventory','Diff','Patch')][string]$PreparedMode='Generate',
    [string]$TemplatePath,
    [string]$ComparisonPath,
    [string]$SpecPath,
    [string]$InstallRoot,
    [string]$WorkRoot,
    [string]$CoordinationDirectory,
    [switch]$SavedAndClosed,
    [switch]$Help
)
$ErrorActionPreference = 'Stop'
if ($Help) { Get-Help -Name $PSCommandPath -Full; return }
$skillRoot = [IO.Path]::GetFullPath((Split-Path $PSScriptRoot -Parent))
$sourceToolkit = Join-Path $skillRoot 'assets/toolkit/source/offline-generator'
. (Join-Path $sourceToolkit 'Database.ps1')
. (Join-Path $sourceToolkit 'ProjectFiles.ps1')
. (Join-Path $sourceToolkit 'Install.ps1')

function Invoke-StagedSmartOperation {
    param($Plan,[string]$Root,[string]$Install)
    $stagedToolkit = Join-Path $Root 'offline-generator'
    $operationArguments = @{Mode=$Plan.operation;TemplatePath=$Plan.projects[0].staged_project;InstallRoot=$Install}
    if ($Plan.operation -eq 'Diff') { $operationArguments.ComparisonPath=$Plan.projects[1].staged_project }
    if ($Plan.spec) { $operationArguments.SpecPath=Join-Path $Root 'specs/layout.json' }
    & (Join-Path $stagedToolkit 'Generate-Project.ps1') @operationArguments
}

function Assert-StagedSmartOperation {
    param($Plan,[string]$Root)
    if ($Plan.schema -cne 'smart-offline-workspace/v2' -or $Plan.saved_closed_attested -isnot [bool] -or -not $Plan.saved_closed_attested) { throw 'Unknown or incomplete preparation manifest' }
    if ($Plan.operation -cnotin @('Generate','Preflight','Inventory','Diff','Patch')) { throw 'Unknown prepared operation' }
    $count = if ($Plan.operation -eq 'Diff') { 2 } else { 1 }
    if (@($Plan.projects).Count -ne $count) { throw 'Prepared project count does not match operation' }
    for ($index=0; $index -lt $count; $index++) {
        $item = $Plan.projects[$index]
        $staged = Join-Path $Root ("templates/$index/" + [IO.Path]::GetFileName($item.source_project))
        if ($item.staged_project -ine $staged) { throw 'Prepared workspace has moved or staging path was altered' }
        Assert-SmartCoordination $item.source_project $Plan.coordination_directory
        Assert-SmartCoordination $staged (Join-Path $Root 'coordination')
        Assert-SmartFileManifest $item.source @(Get-SmartProjectManifest $item.source_project)
        Assert-SmartFileManifest $item.source @(Get-SmartProjectManifest $staged)
    }
    if ($Plan.operation -in @('Generate','Preflight','Patch')) {
        if (-not $Plan.spec) { throw 'Prepared operation is missing a specification record' }
        $stagedSpec = Get-SmartFileRecord (Join-Path $Root 'specs/layout.json')
        if ($stagedSpec.sha256 -cne $Plan.spec.sha256 -or $stagedSpec.bytes -ne $Plan.spec.bytes) { throw 'Staged specification changed' }
        Assert-SmartFileManifest @($Plan.spec) @(Get-SmartFileRecord $Plan.spec.path)
    }
    $stagedManifest = @(Get-SmartToolkitManifest (Join-Path $Root 'offline-generator'))
    Assert-SmartFileManifest $Plan.toolkit $stagedManifest
    Assert-SmartFileManifest @(Get-SmartToolkitManifest $sourceToolkit) $stagedManifest
}

$install = if ($InstallRoot) { [IO.Path]::GetFullPath($InstallRoot) }
$metadata = Get-SmartInstallMetadata $install
$work = if ($WorkRoot) { [IO.Path]::GetFullPath($WorkRoot) }
if ($Mode -in @('VerifyPrepared','RunPrepared')) {
    if (-not $work -or $TemplatePath -or $ComparisonPath -or $SpecPath -or $CoordinationDirectory) { throw 'Use the recorded workspace with -WorkRoot and optionally -InstallRoot' }
    $planFile = Join-Path $work 'workspace_manifest.json'
    Assert-SmartPlainPath $planFile
    $plan = Get-Content -LiteralPath $planFile -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-StagedSmartOperation $plan $work
    if ($Mode -eq 'VerifyPrepared') {
        [pscustomobject]@{mode=$Mode;operation=$plan.operation;work_root=$work;verified=$true;checks_are_file_only=$true;installation=$metadata}
        return
    }
    Assert-SmartInstallMetadata $metadata
    if ($PSCmdlet.ShouldProcess($work,('Run prepared SMART offline '+$plan.operation))) {
        try { Invoke-StagedSmartOperation $plan $work $install }
        finally { Assert-StagedSmartOperation $plan $work }
    }
    return
}
if (-not $TemplatePath) { throw 'Pass -TemplatePath to a saved-and-closed snapshot, or use -Help' }
$operation = if ($Mode -eq 'Prepare') { $PreparedMode } else { $Mode }
$template = [IO.Path]::GetFullPath($TemplatePath)
$coordination = if ($CoordinationDirectory) { [IO.Path]::GetFullPath($CoordinationDirectory) }
Assert-SmartCoordination $template $coordination
$projectRecords = @([pscustomobject]@{source_project=$template;source=@(Get-SmartProjectManifest $template);staged_project=$null})
if ($operation -eq 'Diff') {
    if (-not $ComparisonPath) { throw 'Diff requires -ComparisonPath' }
    $comparison = [IO.Path]::GetFullPath($ComparisonPath)
    Assert-SmartCoordination $comparison $coordination
    $projectRecords += [pscustomobject]@{source_project=$comparison;source=@(Get-SmartProjectManifest $comparison);staged_project=$null}
} elseif ($ComparisonPath) { throw '-ComparisonPath is specific to Diff' }
$specRecord = $null
$spec = $null
$ready = $false
$specIssue = $null
if ($SpecPath) {
    if ($operation -in @('Inventory','Diff')) { throw 'This operation does not use a specification' }
    $specRecord = Get-SmartFileRecord ([IO.Path]::GetFullPath($SpecPath))
    $spec = Get-Content -LiteralPath $specRecord.path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($operation -eq 'Patch') {
        . (Join-Path $sourceToolkit 'modules/ExactPatch.ps1')
        Assert-SmartPatchSpecification -PatchSpec $spec
        $ready = $true
    } else {
        [void](Assert-SmartInteger $spec.version 'version' 1 1)
        if ($spec.screens -isnot [array] -or $spec.screens.Count -ne 1) { throw 'Only one new static or representative screen is supported' }
        Assert-SmartScreenSpecification $spec.screens[0]
        try { Assert-SmartScreenSpecification $spec.screens[0] -RequireTargetTemplates; $ready = $true }
        catch { $specIssue = $_.Exception.Message }
    }
    Assert-SmartFileManifest @($specRecord) @(Get-SmartFileRecord $specRecord.path)
}
$report = [ordered]@{
    mode=$Mode;operation=$operation;template=$template;files=$projectRecords[0].source;spec=$SpecPath;spec_valid=($null -ne $specRecord)
    spec_ready_for_generate=$ready;template_readiness_note=$specIssue;installation=$metadata;component_present=$metadata.components[8].present
    component_product_version=$metadata.components[8].product_version;saved_closed_attested=[bool]$SavedAndClosed
    coordination_directory=$coordination;checks_are_file_only=$true;SMART_started=$false;sql_connected=$false
}
if ($Mode -eq 'Inspect') { [pscustomobject]$report; return }
if (-not $SavedAndClosed) { throw 'Attest -SavedAndClosed for all snapshots. The tool never closes SMART or overrides locks' }
if (-not $work) { throw 'A fresh -WorkRoot is required' }
Assert-SmartPlainPath $work
if (Test-Path -LiteralPath $work) { throw 'WorkRoot must not already exist' }
$protectedPaths = @($skillRoot,$install,$coordination) + @($projectRecords | ForEach-Object { Split-Path $_.source_project -Parent })
if ($specRecord) { $protectedPaths += $specRecord.path }
foreach ($path in $protectedPaths | Where-Object { $_ }) {
    if ((Test-SmartPathWithin $work $path) -or (Test-SmartPathWithin $path $work)) { throw "WorkRoot overlaps an input, skill, installation or coordination path: $path" }
}
if ($operation -in @('Generate','Preflight','Patch') -and -not $specRecord) { throw 'This operation requires -SpecPath' }
if ($Mode -ne 'Prepare') {
    if ($operation -in @('Generate','Preflight') -and -not $ready) { throw $specIssue }
    Assert-SmartInstallMetadata $metadata
}
$report.work_root = $work
if (-not $PSCmdlet.ShouldProcess($work,('Stage a fresh SMART offline workspace for '+$operation))) { [pscustomobject]$report; return }
New-Item -ItemType Directory -Path $work | Out-Null
$stagedToolkit = Join-Path $work 'offline-generator'
$toolkitManifest = @(Get-SmartToolkitManifest $sourceToolkit)
Copy-SmartToolkit $sourceToolkit $stagedToolkit $toolkitManifest
$stagedLocks = Join-Path $work 'coordination'
New-Item -ItemType Directory -Path $stagedLocks | Out-Null
for ($index=0; $index -lt $projectRecords.Count; $index++) {
    $project = $projectRecords[$index]
    $destination = Join-Path $work "templates/$index"
    New-Item -ItemType Directory -Path $destination | Out-Null
    $project | Add-Member -NotePropertyName copies -NotePropertyValue @(Copy-SmartProjectFiles $project.source_project $destination $project.source)
    $project.staged_project = Join-Path $destination ([IO.Path]::GetFileName($project.source_project))
    Write-SmartJson (Join-Path $stagedLocks "snapshot_$index.lock.json") ([ordered]@{data_file=$project.staged_project;offline_access_allowed=$true;saved_and_closed_attested=$true})
}
if ($specRecord) {
    New-Item -ItemType Directory -Path (Join-Path $work 'specs') | Out-Null
    Copy-SmartVerifiedFile $specRecord (Join-Path $work 'specs/layout.json') | Out-Null
}
$plan = [pscustomobject]@{
    schema='smart-offline-workspace/v2';operation=$operation;saved_closed_attested=$true;coordination_directory=$coordination
    projects=$projectRecords;spec=$specRecord;toolkit=$toolkitManifest
}
Assert-StagedSmartOperation $plan $work
Write-SmartJson (Join-Path $work 'workspace_manifest.json') $plan
Write-SmartJson (Join-Path $work 'snapshot_copy_manifest.json') $projectRecords
Write-SmartJson (Join-Path $work 'preflight.json') $report
if ($Mode -ne 'Prepare') {
    try { Invoke-StagedSmartOperation $plan $work $install }
    finally { Assert-StagedSmartOperation $plan $work }
} else { [pscustomobject]$report }
