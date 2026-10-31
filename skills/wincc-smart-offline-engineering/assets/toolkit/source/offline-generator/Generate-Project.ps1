# SPDX-License-Identifier: MIT
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SpecPath,
    [Parameter(Mandatory)][string]$TemplatePath,
    [string]$OutputDirectory,
    [Parameter(Mandatory)][string]$InstallRoot
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Database.ps1')
$workspace=[IO.Path]::GetFullPath((Split-Path $PSScriptRoot -Parent))
$template=[IO.Path]::GetFullPath($TemplatePath)
$specFile=[IO.Path]::GetFullPath($SpecPath)
$install=[IO.Path]::GetFullPath($InstallRoot)
$workspacePrefix=$workspace+[IO.Path]::DirectorySeparatorChar
if(-not $template.StartsWith($workspacePrefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Use an immutable saved-and-closed workspace template copy'}
if([IO.Path]::GetExtension($template) -ne '.hmismart'){throw 'Template must be .hmismart'}
if(-not (Test-Path -LiteralPath $template -PathType Leaf)){throw 'Template missing'}
if(-not (Test-Path -LiteralPath (Join-Path $install 'Transformers\HmiBasicTransformer.dll') -PathType Leaf)){throw 'Compatible installed SMART native components are required'}
$spec=Get-Content -LiteralPath $specFile -Raw -Encoding UTF8 | ConvertFrom-Json
[void](Assert-SmartInteger $spec.version 'version' 1 1)
if($spec.screens -isnot [array] -or @($spec.screens).Count -ne 1){throw 'Version1 currently supports exactly one independent new screen in a screens array'}
Assert-SmartScreenSpecification $spec.screens[0] -RequireTargetTemplates
if(-not $OutputDirectory){$OutputDirectory=Join-Path $workspace ('verification\runs\'+[DateTime]::UtcNow.ToString('yyyyMMdd_HHmmss')+'_'+[Guid]::NewGuid().ToString('N').Substring(0,8))}
$runDirectory=[IO.Path]::GetFullPath($OutputDirectory)
$allowedRuns=[IO.Path]::GetFullPath((Join-Path $workspace 'verification\runs'))+[IO.Path]::DirectorySeparatorChar
if(-not $runDirectory.StartsWith($allowedRuns,[StringComparison]::OrdinalIgnoreCase)){throw 'Output must be a fresh subdirectory under verification/runs'}
if(Test-Path -LiteralPath $runDirectory){throw 'Refusing to overwrite an existing run or evidence directory'}
$lockDirectory=Join-Path $workspace 'coordination'
foreach($lockFile in @(Get-ChildItem -LiteralPath $lockDirectory -Filter '*.lock.json' -File -ErrorAction SilentlyContinue)){
    $lock=Get-Content -LiteralPath $lockFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    if($lock.data_file -and [IO.Path]::GetFullPath($lock.data_file) -eq $template -and ($lock.offline_access_allowed -isnot [bool] -or $lock.offline_access_allowed -ne $true)){throw "Template is reserved for GUI or its lock is invalid: $($lockFile.FullName)"}
}
$templateBase=[IO.Path]::GetFileNameWithoutExtension($template)
$templateFolder=Split-Path $template -Parent
$templateLog=Join-Path $templateFolder ($templateBase+'_log.ldfsmart')
if(-not (Test-Path -LiteralPath $templateLog -PathType Leaf)){throw 'Matching saved-and-closed project log is required'}
$testDirectory=Join-Path $runDirectory 'generated_project'
$reportDirectory=Join-Path $runDirectory 'reports'
New-Item -ItemType Directory -Path $testDirectory,$reportDirectory | Out-Null
$copyManifest=New-Object 'Collections.Generic.List[object]'
$copyFiles=@(Get-Item -LiteralPath $template;Get-Item -LiteralPath $templateLog;Get-ChildItem -LiteralPath $templateFolder -File | Where-Object {$_.Name.StartsWith($templateBase+'_',[StringComparison]::OrdinalIgnoreCase) -and $_.Extension -eq '.data'})
foreach($source in $copyFiles){
    $destination=Join-Path $testDirectory $source.Name
    # Share-read denies writers during copying and fails on an open engineering DB.
    $reader=[IO.File]::Open($source.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
        $sha=[Security.Cryptography.SHA256]::Create()
        try {$before=[BitConverter]::ToString($sha.ComputeHash($reader)).Replace('-','')} finally {$sha.Dispose()}
        $reader.Position=0
        $writer=[IO.File]::Open($destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try {$reader.CopyTo($writer)} finally {$writer.Dispose()}
        $copy=(Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash
        $reader.Position=0
        $sha=[Security.Cryptography.SHA256]::Create()
        try {$after=[BitConverter]::ToString($sha.ComputeHash($reader)).Replace('-','')} finally {$sha.Dispose()}
        if($before -ne $after -or $before -ne $copy){throw 'Source/copy hash protection failed'}
        $copyManifest.Add([pscustomobject]@{source=$source.FullName;copy=$destination;bytes=$reader.Length;sha256=$before;triple_equal=$true})
    } finally {$reader.Dispose()}
}
Write-SmartJson (Join-Path $reportDirectory 'template_copy_manifest.json') $copyManifest.ToArray()
Copy-Item -LiteralPath $specFile -Destination (Join-Path $reportDirectory 'layout.json')
$localDbTool=(Get-Command SqlLocalDB.exe -ErrorAction Stop).Source
$dotnet=(Get-Command dotnet.exe -ErrorAction Stop).Source
$sourceArchive=Join-Path $reportDirectory 'tool_source'
New-Item -ItemType Directory -Path $sourceArchive | Out-Null
$sourceRecords=New-Object 'Collections.Generic.List[object]'
$sourceFiles=@(Get-Item -LiteralPath (Join-Path $PSScriptRoot 'Generate-Project.ps1'),(Join-Path $PSScriptRoot 'Database.ps1');Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'modules') -Filter '*.ps1' -File;Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'NativeInterop') -File | Where-Object {$_.Extension -in @('.cs','.csproj') -or $_.Name -eq 'NuGet.Config'})
foreach($sourceFile in $sourceFiles){
    $relative=$sourceFile.FullName.Substring($PSScriptRoot.Length).TrimStart('\')
    $archivePath=Join-Path $sourceArchive $relative
    New-Item -ItemType Directory -Force -Path (Split-Path $archivePath -Parent) | Out-Null
    $before=(Get-FileHash -LiteralPath $sourceFile.FullName -Algorithm SHA256).Hash
    Copy-Item -LiteralPath $sourceFile.FullName -Destination $archivePath
    $after=(Get-FileHash -LiteralPath $sourceFile.FullName -Algorithm SHA256).Hash
    $archived=(Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
    if($before -ne $after -or $before -ne $archived){throw 'Tool source changed during archival'}
    $sourceRecords.Add([pscustomobject]@{path=$sourceFile.FullName;archive=$archivePath;sha256=$before;copy_sha256=$archived;triple_equal=$true})
}
Write-SmartJson (Join-Path $reportDirectory 'tool_source_manifest.json') $sourceRecords.ToArray()
$nativeProject=Join-Path $sourceArchive 'NativeInterop\NativeInterop.csproj'
$nativeDll=Join-Path $sourceArchive 'NativeInterop\bin\Release\net10.0-windows\NativeInterop.dll'
$buildLog=@(& $dotnet build $nativeProject --configuration Release --nologo --verbosity minimal --ignore-failed-sources 2>&1 | ForEach-Object {[string]$_})
$buildLog | Set-Content -LiteralPath (Join-Path $reportDirectory 'native_build.txt') -Encoding UTF8
if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $nativeDll)){throw 'Native data-only helper build failed'}
. (Join-Path $sourceArchive 'modules\StaticScreen.ps1')
$interactiveModule=Join-Path $sourceArchive 'modules\InteractiveControls.ps1'
if(Test-Path -LiteralPath $interactiveModule){. $interactiveModule}
. (Join-Path $sourceArchive 'modules\GeneratedScreen.ps1')
$instance='CodexHmismartVerify_'+[Guid]::NewGuid().ToString('N').Substring(0,12)
$database='CodexSmartGenerated'
$events=New-Object 'Collections.Generic.List[object]'
$created=$false;$attached=$false;$connection=$null;$context=$null;$failure=$null
$summary=[ordered]@{started_utc=[DateTime]::UtcNow.ToString('o');instance=$instance;database=$database;template=$template;output_project=Join-Path $testDirectory ($templateBase+'.hmismart');output_log=Join-Path $testDirectory ($templateBase+'_log.ldfsmart');spec=$spec;native_cli=$nativeDll;native_cli_sha256=(Get-FileHash -LiteralPath $nativeDll -Algorithm SHA256).Hash;engineering_host_started_by_generator=$false;engineering_project_loaded=$false;engineering_compiled=$false;runtime_or_download_performed=$false;success=$false}
function Invoke-OwnLocalDb([string[]]$Arguments){
    $output=@(& $localDbTool @Arguments 2>&1 | ForEach-Object {[string]$_})
    $code=$LASTEXITCODE
    $events.Add([pscustomobject]@{utc=[DateTime]::UtcNow.ToString('o');arguments=$Arguments;exit_code=$code;output=$output})
    Write-SmartJson (Join-Path $reportDirectory 'lifecycle.json') $events.ToArray()
    if($code -ne 0){throw ('LocalDB command failed: '+($Arguments -join ' ')+': '+($output -join ' '))}
    return $output
}
function Attach-GeneratedCopy {
    $data=$summary.output_project.Replace("'","''");$log=$summary.output_log.Replace("'","''")
    Invoke-SmartNonQuery $context "CREATE DATABASE [$database] ON (FILENAME=N'$data'),(FILENAME=N'$log') FOR ATTACH;" | Out-Null
    $script:attached=$true
    Invoke-SmartNonQuery $context "USE [$database];" | Out-Null
}
function Detach-GeneratedCopy {
    Invoke-SmartNonQuery $context 'USE [master];' | Out-Null
    Invoke-SmartNonQuery $context 'EXEC master.dbo.sp_detach_db @dbname=@database;' @{database=$database} | Out-Null
    $script:attached=$false
}
function Invoke-SmartNative {
    param($Context,[Parameter(Mandatory)][string]$Operation,[Parameter(Mandatory)]$Payload)
    if($Operation -notmatch '^[A-Za-z]+$'){throw 'Invalid native operation name'}
    $nativeDirectory=Join-Path $Context.OutputDirectory ('native_'+$Operation+'_'+[Guid]::NewGuid().ToString('N').Substring(0,8))
    New-Item -ItemType Directory -Path $nativeDirectory | Out-Null
    $inputFile=Join-Path $nativeDirectory 'input.json';$outputFile=Join-Path $nativeDirectory 'output.json'
    $types=Get-Content -LiteralPath $Context.TypesMapPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-SmartJson $inputFile ([ordered]@{installRoot=$Context.InstallRoot;typeMap=$types;operation=$Operation;payload=$Payload})
    # Start only our own data console, hidden, with a bounded execution time.
    # Quote Windows argv correctly; JSON encoding is not shell quoting.
    $arguments=@($Context.NativeCli,$inputFile,$outputFile | ForEach-Object {'"'+[regex]::Replace([regex]::Replace($_,'(\\*)"','$1$1\"'),'(\\+)$','$1$1')+'"'})
    $process=Start-Process -FilePath $dotnet -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $nativeDirectory 'stdout.txt') -RedirectStandardError (Join-Path $nativeDirectory 'stderr.txt')
    try {
        if(-not $process.WaitForExit(60000)){$process.Kill();throw "Native $Operation exceeded 60 seconds; only its own helper process was stopped"}
        $nativeExit=$process.ExitCode
    } finally {$process.Dispose()}
    if($nativeExit -ne 0 -or -not (Test-Path -LiteralPath $outputFile)){throw "Native $Operation failed; see $nativeDirectory"}
    $result=Get-Content -LiteralPath $outputFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if($result.error){throw "Native $Operation failed: $($result.error)"}
    return $result
}
try {
    $summary.existing_instances_before=@(Invoke-OwnLocalDb @('info'))
    if($summary.existing_instances_before -contains $instance -or $instance -in @('WINCCFLEX2022','MSSQLLocalDB')){throw 'Disposable instance isolation failed'}
    Invoke-OwnLocalDb @('create',$instance,'16.0') | Out-Null;$created=$true
    Invoke-OwnLocalDb @('start',$instance) | Out-Null
    $summary.instance_info=@(Invoke-OwnLocalDb @('info',$instance))
    Add-Type -AssemblyName System.Data
    $connection=New-Object Data.SqlClient.SqlConnection('Data Source=(localdb)\'+$instance+';Initial Catalog=master;Integrated Security=True;Pooling=False;Connect Timeout=30')
    $connection.Open()
    $context=[pscustomobject]@{Connection=$connection;Transaction=$null;OutputDirectory=$reportDirectory;NativeCli=$nativeDll;NativeBuildDirectory=Split-Path $nativeDll -Parent;InstallRoot=$install;TypesMapPath=Join-Path $reportDirectory 'type_map.json';ProcedureCalls=New-Object 'Collections.Generic.List[object]'}
    Attach-GeneratedCopy
    $version=@(Invoke-SmartQuery $context "SELECT SERVERPROPERTY('ProductVersion') sql_version, DATABASEPROPERTYEX(DB_NAME(),'Version') database_format, DB_NAME() database_name;")
    Write-SmartJson (Join-Path $reportDirectory 'attached_version.json') $version
    Write-SmartJson $context.TypesMapPath @(Invoke-SmartQuery $context 'SELECT TypeCode,TypeName FROM dbo.HmiTypeTable ORDER BY TypeCode;')
    $before=@(Get-SmartTableSnapshot $context)
    Write-SmartJson (Join-Path $reportDirectory 'snapshot_before.json') $before
    $context.Transaction=$connection.BeginTransaction()
    $plan=Add-GeneratedScreen -Context $context -ScreenSpec $spec.screens[0]
    Write-SmartJson (Join-Path $reportDirectory 'generation_plan.json') $plan
    $after=@(Get-SmartTableSnapshot $context)
    Write-SmartJson (Join-Path $reportDirectory 'snapshot_after_generation.json') $after
    $changes=@(Compare-SmartSnapshots $before $after)
    Write-SmartJson (Join-Path $reportDirectory 'generation_changes.json') $changes
    Assert-SmartExpectedChanges $changes $plan.ExpectedTableChanges
    $context.Transaction.Commit();$context.Transaction.Dispose();$context.Transaction=$null
    $summary.expected_changes_verified=$true
    $summary.plan=$plan
    Detach-GeneratedCopy;Attach-GeneratedCopy
    $reloaded=@(Get-SmartTableSnapshot $context)
    Write-SmartJson (Join-Path $reportDirectory 'snapshot_after_reload.json') $reloaded
    $reloadChanges=@(Compare-SmartSnapshots $after $reloaded)
    Write-SmartJson (Join-Path $reportDirectory 'reload_changes.json') $reloadChanges
    if($reloadChanges.Count -ne 0){throw 'Reload changed user-table contents'}
    $summary.reload_all_tables_identical=$true
    $summary.user_table_count=$reloaded.Count
    $summary.checkdb=@(Invoke-SmartQuery $context "DBCC CHECKDB ([$database]) WITH NO_INFOMSGS;")
    if($summary.checkdb.Count -ne 0){throw 'CHECKDB reported diagnostics'}
    $summary.checkdb_pass=$true
    if(-not (Get-Command Test-GeneratedScreenReadback -ErrorAction SilentlyContinue)){throw 'Module does not implement required native readback'}
    $summary.native_readback=Test-GeneratedScreenReadback -Context $context -Plan $plan
    Assert-SmartReadbackResult $summary.native_readback
    Write-SmartJson (Join-Path $reportDirectory 'native_procedure_calls.json') $context.ProcedureCalls.ToArray()
    $summary.success=$true
} catch {
    $failure=$_
    $summary.error=$_.Exception.ToString()
    if($context -and $context.Transaction){
        try {$context.Transaction.Rollback();$summary.transaction_rolled_back=$true}catch{$summary.rollback_error=$_.Exception.Message}
        $context.Transaction.Dispose();$context.Transaction=$null
    }
} finally {
    if($connection -and $connection.State -eq 'Open'){
        try {if($attached){Detach-GeneratedCopy};$summary.final_detach_succeeded=$true}catch{$summary.detach_error=$_.Exception.ToString();$summary.success=$false}
        $connection.Close();$connection.Dispose()
    }
    if($created){
        try {Invoke-OwnLocalDb @('stop',$instance) | Out-Null;$summary.instance_stopped=$true}catch{$summary.stop_error=$_.Exception.ToString();$summary.success=$false}
        try {Invoke-OwnLocalDb @('delete',$instance) | Out-Null;$summary.instance_deleted=$true}catch{$summary.delete_error=$_.Exception.ToString();$summary.success=$false}
    }
    $summary.source_protection=@($copyManifest.ToArray() | ForEach-Object {
        $record=[ordered]@{path=$_.source;expected=$_.sha256;unchanged=$false}
        try {$actual=(Get-FileHash -LiteralPath $_.source -Algorithm SHA256).Hash;$record.current=$actual;$record.unchanged=($actual -eq $_.sha256)}catch{$record.error=$_.Exception.ToString();$summary.success=$false}
        [pscustomobject]$record
    })
    if(@($summary.source_protection | Where-Object {-not $_.unchanged}).Count -ne 0){$summary.success=$false;$summary.source_changed=$true}
    $summary.output_hashes=@($summary.output_project,$summary.output_log | ForEach-Object {
        $record=[ordered]@{path=$_}
        try {$record.bytes=(Get-Item -LiteralPath $_).Length;$record.sha256=(Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash}catch{$record.error=$_.Exception.ToString();$summary.success=$false}
        [pscustomobject]$record
    })
    $summary.finished_utc=[DateTime]::UtcNow.ToString('o')
    Write-SmartJson (Join-Path $reportDirectory 'summary.json') $summary
    Write-Output ('Report: '+(Join-Path $reportDirectory 'summary.json'))
    Write-Output ('Generated: '+$summary.output_project+'; success='+$summary.success+'; own instance deleted='+$summary.instance_deleted)
}
if($failure){throw $failure}
if(-not $summary.success){throw 'Generation or cleanup failed; consult summary.json'}
