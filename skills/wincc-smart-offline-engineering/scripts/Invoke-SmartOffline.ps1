# SPDX-License-Identifier: MIT
<#
.SYNOPSIS
Read-only inspection or fresh staging for the bounded SMART V5 offline generator.
.DESCRIPTION
Inspect hashes a saved project pair and optional resources, validates a version 1
specification, and checks paths without SMART, vendor code, SQL, or LocalDB.
Prepare stages a new workspace. Generate stages then runs the static/representative
generator. Experimental status-flow is excluded. -WhatIf creates no files.
.EXAMPLE
.\Invoke-SmartOffline.ps1 -Help
.EXAMPLE
.\Invoke-SmartOffline.ps1 -TemplatePath $snapshot -SpecPath $layout -InstallRoot $installation
.EXAMPLE
.\Invoke-SmartOffline.ps1 -Mode Prepare -SavedAndClosed -TemplatePath $snapshot -SpecPath $layout -WorkRoot $newWork -WhatIf
#>
[CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='Low')]
param(
    [ValidateSet('Inspect','Prepare','Generate')][string]$Mode='Inspect',
    [string]$TemplatePath,
    [string]$SpecPath,
    [string]$InstallRoot,
    [string]$WorkRoot,
    [string]$CoordinationDirectory,
    [switch]$SavedAndClosed,
    [switch]$Help
)
$ErrorActionPreference='Stop'
if($Help){Get-Help -Name $PSCommandPath -Full;return}
if(-not $TemplatePath){throw 'Pass -TemplatePath to an immutable saved-and-closed snapshot, or use -Help.'}
$skillRoot=[IO.Path]::GetFullPath((Split-Path $PSScriptRoot -Parent))
$sourceToolkit=Join-Path $skillRoot 'assets\toolkit\source\offline-generator'
. (Join-Path $sourceToolkit 'Database.ps1')
function Resolve-TaskPath([string]$Path){return [IO.Path]::GetFullPath($Path)}
function Is-Within([string]$Path,[string]$Directory){
    $base=$Directory.TrimEnd('\','/')
    return $Path.Equals($base,[StringComparison]::OrdinalIgnoreCase) -or $Path.StartsWith($base+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)
}
function Get-ReadableHash([string]$Path){
    $reader=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
        $sha=[Security.Cryptography.SHA256]::Create()
        try{return [BitConverter]::ToString($sha.ComputeHash($reader)).Replace('-','')}finally{$sha.Dispose()}
    } finally {$reader.Dispose()}
}
$template=Resolve-TaskPath $TemplatePath
if([IO.Path]::GetExtension($template) -ine '.hmismart'){throw 'Template must be .hmismart.'}
if(-not(Test-Path -LiteralPath $template -PathType Leaf)){throw 'Template file missing.'}
$templateDirectory=Split-Path $template -Parent
$projectBase=[IO.Path]::GetFileNameWithoutExtension($template)
$projectLog=Join-Path $templateDirectory ($projectBase+'_log.ldfsmart')
if(-not(Test-Path -LiteralPath $projectLog -PathType Leaf)){throw 'Matching _log.ldfsmart is required; do not rebuild a missing log.'}
$locks=@()
if($CoordinationDirectory){
    $coordination=Resolve-TaskPath $CoordinationDirectory
    if(-not(Test-Path -LiteralPath $coordination -PathType Container)){throw 'Supplied coordination directory missing.'}
    $locks=@(Get-ChildItem -LiteralPath $coordination -Filter '*.lock.json' -File)
    foreach($file in $locks){
        $lock=Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        if($lock.data_file -and (Resolve-TaskPath $lock.data_file) -eq $template -and ($lock.offline_access_allowed -isnot [bool] -or $lock.offline_access_allowed -ne $true)){throw ('Template is reserved for GUI or lock is invalid: '+$file.FullName)}
    }
}
$sourceFiles=@(Get-Item -LiteralPath $template;Get-Item -LiteralPath $projectLog;Get-ChildItem -LiteralPath $templateDirectory -File | Where-Object {$_.Name.StartsWith($projectBase+'_',[StringComparison]::OrdinalIgnoreCase) -and $_.Extension -ieq '.data'})
$sourceManifest=@(foreach($file in $sourceFiles){[pscustomobject]@{path=$file.FullName;bytes=$file.Length;sha256=(Get-ReadableHash $file.FullName)}})
$specFile=$null
if($SpecPath){
    $specFile=Resolve-TaskPath $SpecPath
    $spec=Get-Content -LiteralPath $specFile -Raw -Encoding UTF8 | ConvertFrom-Json
    [void](Assert-SmartInteger $spec.version 'version' 1 1)
    if($spec.screens -isnot [array] -or @($spec.screens).Count -ne 1){throw 'Only one new static/representative screen is supported; experimental status-flow is excluded.'}
    Assert-SmartScreenSpecification $spec.screens[0]
}
$install=$null;$componentPath=$null;$componentVersion=$null;$componentPresent=$false
if($InstallRoot){
    $install=Resolve-TaskPath $InstallRoot
    $componentPath=Join-Path $install 'Transformers\HmiBasicTransformer.dll'
    $componentPresent=Test-Path -LiteralPath $componentPath -PathType Leaf
    if($componentPresent){$componentVersion=[Diagnostics.FileVersionInfo]::GetVersionInfo($componentPath).ProductVersion}
}
$dotnet=Get-Command dotnet.exe -ErrorAction SilentlyContinue
$localdb=Get-Command SqlLocalDB.exe -ErrorAction SilentlyContinue
$report=[ordered]@{
    mode=$Mode;template=$template;files=$sourceManifest;spec=$specFile;spec_valid=($null -ne $specFile)
    install_root=$install;component_present=$componentPresent;component_product_version=$componentVersion
    dotnet_path=$(if($dotnet){$dotnet.Source}else{$null});localdb_path=$(if($localdb){$localdb.Source}else{$null})
    saved_closed_attested=[bool]$SavedAndClosed;coordination_directory=$CoordinationDirectory;locks_checked=$locks.Count
    checks_are_file_only=$true;environment_compatibility_proven=$false;SMART_started=$false;sql_connected=$false
    historical_case_note='Historical appearance binding was rejected by user testing; later candidates have offline evidence only, not engineering recognition.'
}
if($specFile){
    try {Assert-SmartScreenSpecification $spec.screens[0] -RequireTargetTemplates;$report.spec_ready_for_generate=$true}
    catch {$report.spec_ready_for_generate=$false;$report.template_readiness_note=$_.Exception.Message}
}
if($Mode -eq 'Inspect'){[pscustomobject]$report;return}
if(-not $SavedAndClosed){throw 'Prepare/Generate require -SavedAndClosed for an already closed snapshot. This tool never closes SMART or overrides locks.'}
if(-not $specFile -or -not $WorkRoot){throw 'Prepare/Generate require -SpecPath and -WorkRoot.'}
$work=Resolve-TaskPath $WorkRoot
if(Test-Path -LiteralPath $work){throw 'WorkRoot must not already exist; evidence is never overwritten.'}
foreach($protected in @($templateDirectory,$skillRoot,$install,$CoordinationDirectory | Where-Object {$_})){
    $protected=Resolve-TaskPath $protected
    if((Is-Within $work $protected) -or (Is-Within $protected $work)){throw ('WorkRoot overlaps protected input, skill, installation, or locks: '+$protected)}
}
if($Mode -eq 'Generate'){Assert-SmartScreenSpecification $spec.screens[0] -RequireTargetTemplates}
if($Mode -eq 'Generate' -and (-not $install -or -not $componentPresent -or -not $dotnet -or -not $localdb)){throw 'Generate requires explicit compatible -InstallRoot, dotnet.exe and SqlLocalDB.exe. See workflow dependencies.'}
$report.work_root=$work
$report.generator='offline-generator\Generate-Project.ps1'
if(-not $PSCmdlet.ShouldProcess($work,('Create fresh staged SMART workspace; mode='+$Mode))){[pscustomobject]$report;return}
New-Item -ItemType Directory -Path $work | Out-Null
$stagedToolkit=Join-Path $work 'offline-generator'
Copy-Item -LiteralPath $sourceToolkit -Destination $stagedToolkit -Recurse
$stagedTemplates=Join-Path $work 'templates'
$stagedSpecs=Join-Path $work 'specs'
$stagedLocks=Join-Path $work 'coordination'
New-Item -ItemType Directory -Path $stagedTemplates,$stagedSpecs,$stagedLocks | Out-Null
$copies=New-Object 'Collections.Generic.List[object]'
foreach($file in $sourceFiles){
    $destination=Join-Path $stagedTemplates $file.Name
    $reader=[IO.File]::Open($file.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
        $sha=[Security.Cryptography.SHA256]::Create()
        try{$before=[BitConverter]::ToString($sha.ComputeHash($reader)).Replace('-','')}finally{$sha.Dispose()}
        $expected=@($sourceManifest | Where-Object {$_.path -eq $file.FullName})[0].sha256
        if($before -ne $expected){throw 'Snapshot changed after inspection; staged workspace is incomplete and must not be generated.'}
        $reader.Position=0
        $writer=[IO.File]::Open($destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$reader.CopyTo($writer)}finally{$writer.Dispose()}
        $copyHash=Get-ReadableHash $destination
        $reader.Position=0
        $sha=[Security.Cryptography.SHA256]::Create()
        try{$after=[BitConverter]::ToString($sha.ComputeHash($reader)).Replace('-','')}finally{$sha.Dispose()}
        if($before -ne $after -or $before -ne $copyHash){throw 'Snapshot triple-hash copy protection failed.'}
        $copies.Add([pscustomobject]@{source=$file.FullName;copy=$destination;sha256=$before;triple_equal=$true})
    } finally {$reader.Dispose()}
}
$stagedSpec=Join-Path $stagedSpecs 'layout.json'
Copy-Item -LiteralPath $specFile -Destination $stagedSpec
$stagedTemplate=Join-Path $stagedTemplates ([IO.Path]::GetFileName($template))
Write-SmartJson (Join-Path $work 'snapshot_copy_manifest.json') $copies.ToArray()
Write-SmartJson (Join-Path $stagedLocks 'snapshot.lock.json') ([ordered]@{data_file=$stagedTemplate;offline_access_allowed=$true;source=$template;source_saved_and_closed_attested=$true;owner='Invoke-SmartOffline.ps1';purpose='fresh offline staging; no GUI access'})
$report.staged_template=$stagedTemplate;$report.staged_spec=$stagedSpec
Write-SmartJson (Join-Path $work 'preflight.json') $report
if($Mode -eq 'Generate'){
    & (Join-Path $stagedToolkit 'Generate-Project.ps1') -SpecPath $stagedSpec -TemplatePath $stagedTemplate -InstallRoot $install
}
[pscustomobject]$report
