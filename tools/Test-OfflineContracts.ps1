# SPDX-License-Identifier: MIT
[CmdletBinding()]
param([string]$RepositoryRoot=(Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference='Stop'
$skill=Join-Path $RepositoryRoot 'skills/wincc-smart-offline-engineering'
$toolkit=Join-Path $skill 'assets/toolkit/source/offline-generator'
$passed=0
$assertions=New-Object 'Collections.Generic.List[string]'
function Assert-Case([string]$Name,[scriptblock]$Action,[switch]$MustReject){
    $rejected=$false
    try { & $Action | Out-Null } catch { $rejected=$true }
    if($rejected -ne [bool]$MustReject){throw ('Contract assertion failed: '+$Name)}
    $script:passed++
    $assertions.Add($Name)
}
# Parse files without executing generator, wrapper, native console or SQL code.
foreach($file in @(Get-ChildItem -LiteralPath $RepositoryRoot -Recurse -Filter '*.ps1' -File)){
    $tokens=$null;$parseErrors=$null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$parseErrors)
    if(@($parseErrors).Count){throw ('PowerShell syntax error: '+$file.Name+': '+($parseErrors -join ';'))}
}
# This module only defines functions. Only pure specification/row guards are used.
. (Join-Path $toolkit 'Database.ps1')
$static=Get-Content -LiteralPath (Join-Path $skill 'assets/toolkit/examples/static-screen.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$representative=Get-Content -LiteralPath (Join-Path $skill 'assets/toolkit/examples/representative-screen.json') -Raw -Encoding UTF8 | ConvertFrom-Json
Assert-Case 'static example passes bounded schema' {Assert-SmartScreenSpecification $static.screens[0] -RequireTargetTemplates}
Assert-Case 'portable representative is valid unconfigured schema' {Assert-SmartScreenSpecification $representative.screens[0]}
Assert-Case 'unconfigured representative cannot Generate' {Assert-SmartScreenSpecification $representative.screens[0] -RequireTargetTemplates} -MustReject
foreach($bad in @($true,1.5,'1')){
    $value=$bad
    Assert-Case ('reject non-integer '+$bad.GetType().Name) {Assert-SmartInteger $value 'x' 0 10} -MustReject
}
Assert-Case 'reject out-of-range integer' {Assert-SmartInteger 32 'layer' 0 31} -MustReject
$screen=$representative.screens[0]
$button=@($screen.controls | Where-Object kind -eq 'button')[0]
$io=@($screen.controls | Where-Object kind -eq 'io')[0]
$button | Add-Member -NotePropertyName templateId -NotePropertyValue ([Guid]::NewGuid().ToString())
$io | Add-Member -NotePropertyName templateId -NotePropertyValue ([Guid]::NewGuid().ToString())
$screen | Add-Member -NotePropertyName setValueEntryTemplateId -NotePropertyValue ([Guid]::NewGuid().ToString())
Assert-Case 'configured synthetic template IDs pass schema only' {Assert-SmartScreenSpecification $screen -RequireTargetTemplates}
foreach($item in @($button,$io,$screen)){
    $property=if($item -eq $screen){'setValueEntryTemplateId'}else{'templateId'}
    $saved=$item.$property
    foreach($bad in @($null,'not-a-guid',[Guid]::Empty.ToString())){
        $item.$property=$bad
        Assert-Case ('reject missing/malformed/empty '+$property) {Assert-SmartScreenSpecification $screen -RequireTargetTemplates} -MustReject
    }
    $item.$property=$saved
}
$setValue=[pscustomobject]@{FunctionId=[Guid]'b21d3eaf-4e31-425c-ad1a-ba4e4002cacc';ParameterCount=2}
Assert-Case 'exact product SetValue identity accepted' {Assert-SmartSetValueEntryTemplate -Rows @($setValue)}
Assert-Case 'missing target entry rejected' {Assert-SmartSetValueEntryTemplate -Rows @()} -MustReject
Assert-Case 'ambiguous target entries rejected' {Assert-SmartSetValueEntryTemplate -Rows @($setValue,$setValue)} -MustReject
$other=[pscustomobject]@{FunctionId=[Guid]::NewGuid();ParameterCount=2}
Assert-Case 'arbitrary two-parameter function rejected' {Assert-SmartSetValueEntryTemplate -Rows @($other)} -MustReject
[pscustomobject]@{passed=$true;assertion_count=$passed;assertions=$assertions.ToArray();scope='Synthetic schema/function identity and PowerShell parse only';generator_executed=$false;vendor_loaded=$false;sql_connected=$false} | ConvertTo-Json -Depth 5
