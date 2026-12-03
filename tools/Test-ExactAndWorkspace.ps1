# SPDX-License-Identifier: MIT
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ScratchRoot)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$skill = Join-Path $repo 'skills/wincc-smart-offline-engineering'
$toolkit = Join-Path $skill 'assets/toolkit/source/offline-generator'
. (Join-Path $toolkit 'Database.ps1')
. (Join-Path $toolkit 'ProjectFiles.ps1')
. (Join-Path $toolkit 'Install.ps1')
. (Join-Path $toolkit 'modules/ExactChanges.ps1')
$entry = Join-Path $skill 'scripts/Invoke-SmartOffline.ps1'
$assertions = [Collections.Generic.List[string]]::new()

function Assert-Result ([string]$Name,[bool]$Condition) {
    if (-not $Condition) { throw "Failed: $Name" }
    $assertions.Add($Name)
}

function Assert-Rejected ([string]$Name,[scriptblock]$Action,[string]$ExpectedError) {
    $observed = $null
    try { & $Action | Out-Null } catch { $observed = $_.Exception.Message }
    if (-not $observed -or $observed -notlike "*$ExpectedError*") { throw "$Name was not rejected for '$ExpectedError'. Observed: $observed" }
    $assertions.Add($Name)
}

function New-TestSnapshot ([object[]]$Records,[string]$Table='HmiScreenItemTable',[string[]]$Columns=$itemColumns) {
    $hashes = @(foreach ($row in $Records) {
        $values = [Collections.Generic.List[object]]::new()
        foreach ($column in $Columns) {
            $name,$type = $column -split ':',2
            $values.Add((ConvertTo-SmartPlannedValue $row.$name $type))
        }
        Get-SmartRowHash $values.ToArray() $sha
    })
    $hashes = @($hashes | Sort-Object)
    [pscustomobject]@{schema='dbo';table=$Table;columns=$Columns;row_count=$hashes.Count;rows_sha256=$hashes;table_sha256=(Get-SmartTableDigest $hashes)}
}

function Get-SmartExactBeforeRow {
    param($Context,$Change)
    $Context | Where-Object { $_.Id -eq $Change.Key.Id -and $_.FkColSessionId -eq $Change.Key.FkColSessionId }
}

$itemColumns = @('Id:uniqueidentifier','FkColSessionId:smallint','LocationX:int','ByteBlob:image','Deleted:bit')
$linked = [byte[]](1,2,3,4)
$selected = [pscustomobject]@{Id=[Guid]::NewGuid();FkColSessionId=-1;LocationX=10;ByteBlob=$linked;Deleted=$false}
$other = [pscustomobject]@{Id=[Guid]::NewGuid();FkColSessionId=-1;LocationX=20;ByteBlob=$linked;Deleted=$false}
$updated = [pscustomobject]@{Id=$selected.Id;FkColSessionId=-1;LocationX=30;ByteBlob=$linked;Deleted=$false}
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $original = New-TestSnapshot @($selected,$other)
    $unrelated = New-TestSnapshot @($other,$other) 'Unrelated'
    $change = [pscustomobject]@{
        Kind='Update';Table='dbo.HmiScreenItemTable';Key=[ordered]@{Id=$selected.Id;FkColSessionId=-1}
        Before=[ordered]@{LocationX=10};After=[ordered]@{LocationX=30}
    }
    $before = @($original,$unrelated)
    $expected = New-SmartExpectedSnapshot -Context @($selected,$other) -Before $before -Changes @($change)
    Assert-SmartExactChanges $expected @((New-TestSnapshot @($updated,$other)),$unrelated)
    Assert-Result 'Complete expected keyed update accepted' ($expected.Rows[0].key.Id -eq $selected.Id)
    $wrongId = $updated.PSObject.Copy()
    $wrongId.Id = [Guid]::NewGuid()
    Assert-Rejected 'Same count with wrong identity' { Assert-SmartExactChanges $expected @((New-TestSnapshot @($wrongId,$other)),$unrelated) } 'pre-write keyed plan'
    $wrongValue = $updated.PSObject.Copy()
    $wrongValue.LocationX = 31
    Assert-Rejected 'Same rows and IDs but different approved field value' { Assert-SmartExactChanges $expected @((New-TestSnapshot @($wrongValue,$other)),$unrelated) } 'pre-write keyed plan'
    $wrongLink = $updated.PSObject.Copy()
    $wrongLink.ByteBlob = [byte[]](1,2,3,5)
    Assert-Rejected 'Same rows with extra binary change outside approved fields' { Assert-SmartExactChanges $expected @((New-TestSnapshot @($wrongLink,$other)),$unrelated) } 'pre-write keyed plan'
    $unrelatedDifferent = New-TestSnapshot @($other,$updated) 'Unrelated'
    Assert-Rejected 'Same count in unrelated table with different duplicate multiplicity' { Assert-SmartExactChanges $expected @((New-TestSnapshot @($updated,$other)),$unrelatedDifferent) } 'dbo.Unrelated'
    $change.Before.LocationX = 12
    Assert-Rejected 'Incorrect explicit preimage rejected before SQL write' { New-SmartExpectedSnapshot @($selected,$other) $before @($change) } 'Unexpected before value'
    $change.Before.LocationX = 10
    Assert-Rejected 'Duplicate planned target rejected' { New-SmartExpectedSnapshot @($selected,$other) $before @($change,$change) } 'Exact row planned twice'
    Assert-Rejected 'Ambiguous target keys rejected' { New-SmartExpectedSnapshot @($selected,$selected) $before @($change) } 'select exactly one original row'
    $newId = [Guid]::NewGuid()
    $insert = [pscustomobject]@{
        Kind='Insert';Table='dbo.HmiScreenItemTable';Key=[ordered]@{Id=$newId;FkColSessionId=-1}
        After=[ordered]@{Id=$newId;FkColSessionId=-1;LocationX=45;ByteBlob=[Convert]::ToBase64String($linked);Deleted=$false}
    }
    $inserted = [pscustomobject]$insert.After
    Assert-SmartExactChanges (New-SmartExpectedSnapshot @($selected,$other) $before @($insert)) @((New-TestSnapshot @($selected,$other,$inserted)),$unrelated)
    Assert-Result 'Full-row insert uses planned identity and typed binary values' $true
    $insert.After.Remove('Deleted')
    Assert-Rejected 'Incomplete insert plan never borrows default from actual row' { New-SmartExpectedSnapshot @($selected,$other) $before @($insert) } 'omits SQL columns'
    $insert.After.Deleted = $false
    $insert.After.Unknown = 0
    Assert-Rejected 'Unknown column rejected' { New-SmartExpectedSnapshot @($selected,$other) $before @($insert) } 'Unknown planned column'
    Assert-Rejected 'Unknown affected SQL type rejected' { ConvertTo-SmartPlannedValue 1 'decimal' } 'Unsupported SQL type'
} finally { $sha.Dispose() }

$scratch = [IO.Path]::GetFullPath($ScratchRoot)
if (Test-Path -LiteralPath $scratch) { throw 'ScratchRoot must be fresh' }
$source = Join-Path $scratch 'source'
New-Item -ItemType Directory -Path $source | Out-Null
foreach ($name in @('Demo.hmismart','Demo_log.ldfsmart','Demo_a.data','Demo_b.data','Demo.data','Other.data')) {
    [IO.File]::WriteAllText((Join-Path $source $name), $name)
}
$project = Join-Path $source 'Demo.hmismart'
$spec = Join-Path $skill 'assets/toolkit/examples/static-screen.json'
$prepared = Join-Path $scratch 'prepared'
$inspect = & $entry -TemplatePath $project -SpecPath $spec
Assert-Result 'Inspect returns all project resource names without a neighboring project' ($inspect.files.Count -eq 5 -and 'Other.data' -notin $inspect.files.name)
Assert-Result 'Inspect does not claim compatible installed components when omitted' (-not $inspect.installation.metadata_compatible)
& $entry -Mode Prepare -SavedAndClosed -TemplatePath $project -SpecPath $spec -WorkRoot $prepared -WhatIf | Out-Null
Assert-Result 'WhatIf leaves workspace absent' (-not (Test-Path -LiteralPath $prepared))
& $entry -Mode Prepare -SavedAndClosed -TemplatePath $project -SpecPath $spec -WorkRoot $prepared | Out-Null
$verified = & $entry -Mode VerifyPrepared -WorkRoot $prepared
Assert-Result 'Prepared manifests verify with no SQL or vendor components' ($verified.verified -and $verified.checks_are_file_only)
$plan = Get-Content -LiteralPath (Join-Path $prepared 'workspace_manifest.json') -Raw | ConvertFrom-Json
$staged = Split-Path $plan.projects[0].staged_project -Parent
$added = Join-Path $source 'Demo_new.data'
[IO.File]::WriteAllText($added, 'unplanned resource')
Assert-Rejected 'Newly appearing source resource blocks a prepared run' { & $entry -Mode VerifyPrepared -WorkRoot $prepared } 'membership changed'
Move-Item -LiteralPath $added -Destination (Join-Path $scratch 'retained_added.data')
$altered = Join-Path $staged 'Demo_b.data'
[IO.File]::WriteAllText($altered, 'changed resource')
Assert-Rejected 'Staged resource tampering blocks prepared run' { & $entry -Mode RunPrepared -WorkRoot $prepared } 'Demo_b.data'
[IO.File]::WriteAllText($altered, 'Demo_b.data')
$tool = Join-Path $prepared 'offline-generator/modules/StaticScreen.ps1'
[IO.File]::AppendAllText($tool, [Environment]::NewLine)
Assert-Rejected 'Staged toolkit tampering blocks prepared run' { & $entry -Mode RunPrepared -WorkRoot $prepared } 'StaticScreen.ps1'
Assert-Result 'Failed verification creates no runs' (-not (Test-Path -LiteralPath (Join-Path $prepared 'verification')))
$wrongInstall = Join-Path $scratch 'fake-install'
New-Item -ItemType Directory -Path $wrongInstall | Out-Null
Copy-Item -LiteralPath ([object].Assembly.Location) -Destination (Join-Path $wrongInstall 'Common.Base.dll')
$install = Get-SmartInstallMetadata $wrongInstall
Assert-Result 'Wrong version of present component is detected' ($install.components[0].present -and -not $install.components[0].compatible)
Assert-Rejected 'Incomplete/wrong component set rejects mutation' { Assert-SmartInstallMetadata $install } 'missing or incompatible'

[pscustomobject]@{passed=$true;assertion_count=$assertions.Count;assertions=$assertions.ToArray();sql_connected=$false;vendor_loaded=$false} | ConvertTo-Json -Depth 5
